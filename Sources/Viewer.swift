import AppKit
import RFBProtocol
import SwiftUI
import rootshellVNC

import NodeSSH

@MainActor final class Viewer: ObservableObject {
    let node: Node
    let session: VNCSession
    let macMotion: MacMotionPolicy?
    let motionVideo: MotionVideo?
    let shell: ShellAccess?
    private var screenFingerprint: String?
    let clipboard: VNCClipboardSynchronizer
    @Published private(set) var savedLogin = SavedLoginState.missing
    @Published var username = String() {
        didSet { if savedLogin == .loaded && !oldValue.utf8.elementsEqual(username.utf8) { savedLogin = .edited } }
    }
    @Published var password = String() {
        didSet { if savedLogin == .loaded && !oldValue.utf8.elementsEqual(password.utf8) { savedLogin = .edited } }
    }
    @Published var remember = false
    @Published var message: String?
    @Published var showingFullDisplay = false
    weak var sessionWindow: SessionWindow? {
        didSet { shell?.window = sessionWindow }
    }
    @Published var observe = false { didSet { updateClipboardSharing() } }
    @Published var shareClipboard: Bool {
        didSet {
            stopTransfer()
            UserDefaults.standard.set(shareClipboard, forKey: "ShareClipboard." + node.id.uuidString)
            updateClipboardSharing()
        }
    }
    @Published var terminalShortcuts = false
    @Published var starting = false
    @Published private(set) var editingLogin = false
    @Published private(set) var waitingForMac = false
    @Published private(set) var waitBegan: Date?
    @Published private(set) var nextWait: Date?
    private var waitTask: Task<Void, Never>?
    private var attempt: Task<Void,Never>?
    private var restoreTask: Task<Void,Never>?
    @Published private(set) var restoring = false
    private var closed = false
    private static weak var selectedViewer: Viewer?
    private var clipboardParticipant = false
    private var clipboardTransfer: Task<Void, Never>?
    private enum TransferKind { case manual, shortcut, copied, automatic }
    private var transferKind: TransferKind?
    // A queued Apple pasteboard update is not an acknowledgement. The active
    // transfer owns the reply until the server echoes the same UTF-8 bytes.
    private final class MacUpload {
        let change: Int
        var expected: String
        var matched = false
        var replied = false
        init(change: Int, text: String) {
            self.change = change
            expected = DesktopClipboard.fingerprint(text)
        }
    }
    private var macUpload: MacUpload?
    private var clipboardMonitor: Task<Void, Never>?
    private var remoteWatch: Task<Void, Never>?
    private var remoteDigest: String?
    private var localChange = 0
    @Published private(set) var clipboardStatus: String?
    private var hintTask: Task<Void, Never>?
    @Published private(set) var clipboardHint: String?

    init(node: Node, clipboardTarget: DesktopClipboard? = nil) {
        self.node = node
        let access = node.viewerMode == .ssh ? ShellAccess(node: node) : nil
        shell = access
        shareClipboard = UserDefaults.standard.bool(forKey: "ShareClipboard." + node.id.uuidString)
        let quality: VNCConfiguration.VideoQualityMode
        switch node.effectiveProfile {
        case .lossless: quality = .fullQuality
        case .balanced, .bandwidth: quality = .standard
        case .accelerated: quality = .adaptive
        }
        var config = VNCConfiguration(preferredPixelFormat: node.effectiveProfile == .bandwidth ? .rgb555 : nil,
                                      videoQualityMode: quality,
                                      displaySizingMode: node.effectiveProfile == .accelerated ? .matchClient : .remoteDisplay,
                                      enableRemoteAudio: false, cursorRendering: .client)
        config.adaptiveFramebufferUpdates = node.usesAdaptiveUpdates
        config.monitorsDisplayProgress = true
        config.reconnectionPolicy = VNCReconnectionPolicy(
            maximumAttempts: 64, initialDelay: 0.75, maximumDelay: 20)
        config.reconnectionPolicy.retryWindow = 900
        config.dialRouteProvider = { [pin = node.tailnetPin] host in
            guard let plan = try await DesktopRoute.plan(host: host, overSSH: false, pin: pin) else { return nil }
            return VNCDialRoute(primary: plan.binding, fallback: plan.secondBinding,
                                required: plan.required, failed: { plan.failedDial() })
        }
        switch node.viewerMode {
        case .apple:
            config.securityPolicy = .macAuthentication
        case .tls: config.securityPolicy = .requireEncryption
        case .ssh:
            config.securityPolicy = .automatic
            config.transportProvider = { host, port in
                guard let access, host == node.endpoint, port == node.viewerPort else {
                    throw VNCProtocolError.authenticationFailed("The SSH destination changed. Reopen this computer.")
                }
                return ShellTunnel(access: access, port: port)
            }
        }
        session = VNCSession(configuration: config)
        macMotion = node.usesMacMotion ? MacMotionPolicy(session: session) : nil
        if node.usesLinuxVideo {
            motionVideo = MotionVideo(session: session, port: node.viewerPort) {
                guard let access else { throw MotionError.inactive }
                return try await access.openVideoChannel()
            }
        } else {
            motionVideo = nil
        }
        clipboard = VNCClipboardSynchronizer(session: session)
        clipboard.setHostFocused(false)
        clipboard.setHostWindowActive(false)
        session.onDisplayVisibilityChanged = { [weak self] _ in self?.updateMotion() }
        session.onServerClipboardText = { [weak self] text in
            guard let receipt = self?.macUpload else { return }
            receipt.replied = true
            receipt.matched = DesktopClipboard.fingerprint(text) == receipt.expected
        }
        clipboard.onTransfer = { [weak self] direction, text in
            guard let self else { return }
            localChange = NSPasteboard.general.changeCount
            switch direction {
            case .deviceToRemote:
                if let macUpload {
                    // URLs and other multi-format items can have a different
                    // plain representation from the pasteboard's string.
                    macUpload.expected = DesktopClipboard.fingerprint(text)
                } else if verifiesMacText, focused, clipboardTransfer == nil {
                    // The synchronizer can detect an external copy first,
                    // particularly when returning from another Mac app.
                    sendMacText(text, kind: .automatic, alreadyQueued: true)
                } else {
                    clipboardStatus = "Text queued for this desktop"
                }
            case .remoteToDevice: clipboardStatus = "Text copied to this Mac"
            }
        }
        updateClipboardSharing()
    }

    private var sharing: Bool {
        !closed && !observe && shareClipboard && clipboardParticipant && session.connectionState.isConnected
            && !awaitingPicture
    }
    var awaitingPicture: Bool {
        node.viewerMode == .apple && node.effectiveProfile == .lossless
            && session.connectionState.isConnected && !session.hasPresentedStandardPicture
    }
    private var focused: Bool {
        sharing && NSApp.isActive && sessionWindow?.isKeyWindow == true
    }
    var verifiesMacText: Bool {
        node.viewerMode == .apple && usesNativeClipboard &&
            session.supportsRemoteClipboardRequest && session.supportsRemoteSharedClipboardControl
    }

    private func updateClipboardSharing() {
        // Native CutText can replace the verified UTF-8 selection on GNOME.
        clipboard.sharedClipboardEnabled = usesNativeClipboard && sharing && macUpload == nil
        guard sharing else {
            if observe || transferKind != .manual { stopTransfer() }
            stopMonitoring()
            return
        }
        guard clipboardMonitor == nil else { return }
        localChange = NSPasteboard.general.changeCount
        clipboardMonitor = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                self?.checkClipboard()
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            }
        }
    }
    private func transferNative(paste: Bool, kind: TransferKind, shortcut: (@MainActor () -> Void)?) {
        if paste {
            guard clipboard.canSendClipboard else { hint("Copy text before sending the clipboard."); return }
            if verifiesMacText, let text = NSPasteboard.general.string(forType: .string), !text.isEmpty {
                sendMacText(text, kind: kind, shortcut: shortcut)
                return
            }
            clipboard.sendClipboard()
            shortcut?()
        } else { clipboard.getClipboard() }
    }
    private func stopWatch() {
        remoteWatch?.cancel()
        remoteWatch = nil
    }
    private func stopMonitoring() {
        clipboardMonitor?.cancel()
        clipboardMonitor = nil
        stopWatch()
        remoteDigest = nil
    }

    // Leaving for another app retains the host change count. Selecting a
    // different Remote Nodes window starts a fresh baseline on both sides.
    private func checkClipboard() {
        guard focused else {
            stopWatch()
            remoteDigest = nil
            return
        }
        guard clipboardTransfer == nil, canSendClipboard else { return }
        let board = NSPasteboard.general
        if localChange != board.changeCount {
            localChange = board.changeCount
            guard board.availableType(from: [.string]) != nil,
                  board.availableType(from: [NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
                                             NSPasteboard.PasteboardType("org.nspasteboard.TransientType")]) == nil else {
                stopWatch()
                remoteDigest = nil
                return
            }
            transfer(paste: true, kind: .automatic)
            return
        }
    }

    var usesNativeClipboard: Bool {
        return true
    }
    var canCopyRemote: Bool {
        guard !observe else { return false }
        return clipboard.canGetClipboard
    }
    var canSendClipboard: Bool {
        guard !observe else { return false }
        return clipboard.canSendClipboard
    }
    private func hint(_ text: String?) {
        hintTask?.cancel()
        clipboardHint = text
        guard text != nil else { return }
        hintTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            self?.clipboardHint = nil
        }
    }
    func updateMotion() {
        guard !closed else { return }
        macMotion?.setActive(session.connectionState.isConnected && session.isDisplayVisible)
        motionVideo?.update()
    }
    func clipboardConnectionChanged(_ active: Bool) {
        if active { updateMotion() }
        else { macMotion?.setActive(false); motionVideo?.stop() }
        stopTransfer()
        stopMonitoring()
        clipboardStatus = nil
        hint(nil)
        if active { updateClipboardSharing() }
        else { clipboard.sharedClipboardEnabled = false }
    }
    func cancelClipboardTransfer() {
        // Only a pending shortcut can type into the wrong field after a
        // click. A copy already sent may finish after switching to a local app.
        if transferKind == .shortcut { stopTransfer() }
    }
    func clipboardWindowResigned() {
        stopWatch()
        remoteDigest = nil
        if transferKind == .automatic || transferKind == .shortcut { stopTransfer() }
    }
    private func stopTransfer() {
        clipboardTransfer?.cancel()
        clipboardTransfer = nil
        transferKind = nil
        if macUpload != nil {
            macUpload = nil
            clipboard.sharedClipboardEnabled = usesNativeClipboard && sharing
            clipboardStatus = nil
        }
    }

    private func sendMacText(_ text: String, kind: TransferKind, alreadyQueued: Bool = false,
                             shortcut: (@MainActor () -> Void)? = nil) {
        let board = NSPasteboard.general
        let receipt = MacUpload(change: board.changeCount, text: text)
        guard receipt.change == board.changeCount, kind == .manual || focused else { return }
        macUpload = receipt
        transferKind = kind
        localChange = receipt.change
        hint(nil)
        clipboardStatus = "Checking text on the remote Mac…"
        // Some Apple servers ignore uploads while auto-pasteboard is enabled.
        // Pause that mode on the same ordered VNC connection. While paused, a
        // readback of an old selection cannot overwrite the local clipboard.
        clipboard.sharedClipboardEnabled = false
        if !alreadyQueued { clipboard.sendClipboard() }
        session.requestRemoteClipboard()
        clipboardTransfer = Task { [weak self] in
            defer {
                if let self, self.macUpload === receipt {
                    self.macUpload = nil
                    self.clipboardTransfer = nil
                    self.transferKind = nil
                    self.clipboard.sharedClipboardEnabled = self.usesNativeClipboard && self.sharing
                }
            }
            var sentWhilePaused = !alreadyQueued
            for tick in 1...80 {
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                guard let self, self.macUpload === receipt, !closed, !observe,
                      session.connectionState.isConnected else { return }
                guard board.changeCount == receipt.change, kind == .manual || focused else {
                    clipboardStatus = nil
                    return
                }
                if receipt.matched {
                    clipboardStatus = "Text confirmed on the remote Mac"
                    shortcut?()
                    return
                }
                if !sentWhilePaused && receipt.replied {
                    sentWhilePaused = true
                    receipt.replied = false
                    clipboard.sendClipboard()
                    session.requestRemoteClipboard()
                } else if [4, 14, 35].contains(tick) {
                    session.requestRemoteClipboard()
                }
            }
            guard let self, self.macUpload === receipt else { return }
            clipboardStatus = "The remote Mac did not confirm the text"
            hint(shortcut == nil ? "Could not confirm the remote clipboard. Try Send Clipboard again."
                                 : "Paste cancelled. The remote Mac did not confirm the new text.")
        }
    }
    func transferClipboard(paste: Bool, shortcut: (@MainActor () -> Void)? = nil) {
        transfer(paste: paste, kind: shortcut == nil ? .manual : .shortcut, shortcut: shortcut)
    }
    private func transfer(paste: Bool, kind: TransferKind, shortcut: (@MainActor () -> Void)? = nil) {
        guard !closed, !observe, !awaitingPicture, session.connectionState.isConnected else { return }
        stopTransfer()
        stopWatch()
        transferNative(paste: paste, kind: kind, shortcut: shortcut)
    }
    func participateInClipboard(_ selected: Bool) {
        if selected {
            if let previous = Self.selectedViewer, previous !== self {
                previous.stopTransfer()
                previous.stopMonitoring()
            }
            Self.selectedViewer = self
        }
        clipboardParticipant = selected
        updateClipboardSharing()
    }
    func restore() {
        guard !closed, !restoring, !starting, session.connectionState.canConnect else { return }
        editingLogin = false
        restoring = true
        message = nil
        let target = node
        restoreTask = Task {
            defer { restoring = false }
            do {
                guard Vault.canRemember else { return }
                if let shell { await shell.loadRemembered() }
                guard !closed, !Task.isCancelled else { return }
                let login = try await Task.detached { try Vault.read(target) }.value
                guard !closed, !Task.isCancelled else { return }
                guard let login else {
                    savedLogin = .missing
                    remember = false
                    return
                }
                username = login.user; password = login.password; remember = true
                savedLogin = .loaded
                screenFingerprint = login.hostFingerprint
                if shell?.hasRestoredLogin != false { beginConnection(loginAction: .keep) }
            } catch {
                guard !closed, !Task.isCancelled else { return }
                savedLogin = .unavailable
                remember = false
                message = "Could not read the saved login from Keychain. " + error.localizedDescription
            }
        }
    }
    func connect() {
        guard !restoring else { return }
        stopWaiting()
        beginConnection(loginAction: savedLogin.change(remember: remember))
    }
    var canRetrySavedLogin: Bool {
        guard !closed, savedLogin == .loaded, remember, !editingLogin,
              session.connectionState.canConnect else { return false }
        if let shell, !shell.hasRestoredLogin { return false }
        if session.connectionState == .disconnected { return true }
        guard case .failed = session.connectionState else { return false }
        switch session.lastError {
        case .timeout, .connectionClosed, .ioError: return true
        default: return false
        }
    }
    var canWaitForMac: Bool {
        canRetrySavedLogin && node.viewerMode == .apple && session.lastError == .timeout
    }
    var connectionMessage: String? {
        if let message { return message }
        if case .failed(let reason) = session.connectionState {
            return failureMessage(fallback: reason)
        }
        return nil
    }
    private func failureMessage(fallback: String) -> String {
        switch session.lastError {
        case .timeout:
            return node.viewerMode == .apple
                ? "The Mac didn’t answer in time. Wake it and check its network connection, then retry."
                : "The computer didn’t answer in time. Check its network connection and screen sharing."
        case .connectionClosed:
            return "The computer closed the connection. Check screen sharing and try again."
        case .ioError(let detail):
            return detail
        default:
            return fallback
        }
    }
    func editLogin() {
        stopWaiting()
        editingLogin = true
    }
    func retrySavedLogin() {
        guard canRetrySavedLogin else { return }
        stopWaiting()
        beginConnection(loginAction: .keep)
    }
    /// Explicitly wait for the same sleeping Mac. Stop at the first response
    /// other than a timeout. No retry after an authentication or trust error.
    func waitForMac() {
        guard canWaitForMac, !waitingForMac, !starting else { return }
        waitingForMac = true
        waitBegan = Date()
        waitTask = Task { [weak self] in
            let deadline = ContinuousClock.now + .seconds(900)
            defer {
                if !Task.isCancelled {
                    self?.waitingForMac = false
                    self?.waitBegan = nil
                    self?.nextWait = nil
                    self?.waitTask = nil
                }
            }
            while !Task.isCancelled && ContinuousClock.now < deadline {
                self?.nextWait = Date().addingTimeInterval(12)
                do { try await Task.sleep(for: .seconds(12)) }
                catch { return }
                guard let self, !Task.isCancelled, ContinuousClock.now < deadline,
                      self.canWaitForMac, !self.starting else { return }
                self.nextWait = nil
                self.beginConnection(loginAction: .keep)
                await self.attempt?.value
                if !self.canWaitForMac { return }
            }
        }
    }
    func stopWaiting() {
        waitTask?.cancel()
        waitTask = nil
        waitingForMac = false
        waitBegan = nil
        nextWait = nil
    }
    func reconnect() {
        guard !closed, !starting, session.connectionState.isConnected else { return }
        if session.reconnect(with: session.configuration) {
            clipboardConnectionChanged(false)
            message = nil
        }
    }
    private func beginConnection(loginAction: SavedLoginState.Change) {
        guard !closed, !starting, session.connectionState.canConnect else { return }
        guard validHost(node.endpoint), validHost(node.sshEndpoint) else {
            message = "Edit this computer and enter a valid address."; return
        }
        if node.viewerMode == .apple && (username.isEmpty || password.isEmpty) {
            message = "Enter the account and password authorized for screen sharing on this Mac."; return
        }
        if let shell {
            if let screenFingerprint,
               HostKeys.stored(host: node.endpoint, port: node.sshPort ?? 22) != screenFingerprint {
                self.screenFingerprint = nil
                password = String()
                savedLogin = .missing
                remember = false
                shell.clear()
                message = "The SSH host key changed or was removed. Verify the computer and enter the logins again."
                return
            }
            do { try shell.prepare(screenFingerprint: screenFingerprint) }
            catch { message = error.localizedDescription; return }
        }
        let login = Login(user: username, password: password)
        starting = true; message = nil; editingLogin = false
        attempt = Task {
            defer { starting = false }
            do {
                try await session.connect(credentials: VNCCredentials(host: node.endpoint, port: node.viewerPort,
                                             password: login.password, username: login.user.isEmpty ? nil : login.user))
                guard !Task.isCancelled, !closed else { session.disconnect(); return }
                do {
                    var accepted = login
                    accepted.hostFingerprint = shell?.verifiedFingerprint
                    screenFingerprint = accepted.hostFingerprint
                    try await Vault.apply(loginAction, login: accepted, for: node)
                    if !closed { savedLogin = savedLogin.after(loginAction) }
                } catch {
                    guard !closed, !Task.isCancelled else { return }
                    message = "Connected, but the Keychain change failed. " + error.localizedDescription
                }
            } catch {
                if !closed && !Task.isCancelled {
                    message = failureMessage(fallback: error.localizedDescription)
                }
            }
        }
    }
    func disconnect() {
        stopWaiting()
        shell?.cancelConnection()
        message = nil
        clipboardConnectionChanged(false)
        attempt?.cancel(); session.disconnect()
    }
    func close() {
        restoreTask?.cancel()
        closed = true
        clipboard.invalidate()
        shell?.clear()
        disconnect()
        password = ""
    }
}

struct ViewerPane: View {
    @ObservedObject var viewer: Viewer
    @State private var recoveryHint: String?
    init(viewer: Viewer) {
        self.viewer = viewer
    }
    private var recoveryStart: Date? {
        if case .reconnecting = viewer.session.connectionState {
            return viewer.session.recoveryStartedAt
        }
        return viewer.waitBegan
    }
    private var dragHandle: some View {
        HStack(spacing: 6) {
            Image(systemName: "circle.grid.3x3.fill")
                .accessibilityHidden(true)
            if viewer.session.isHighPerformanceMode {
                Text("Apple video")
            } else if viewer.session.hasPresentedStandardPicture {
                Text("\(viewer.session.framebufferWidth) × \(viewer.session.framebufferHeight)")
                    .monospacedDigit()
            }
        }
        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        .frame(minWidth: 24, maxWidth: .infinity, minHeight: 38, alignment: .leading)
        .overlay { SessionDragArea() }
    }

    @ViewBuilder private var exitFullScreen: some View {
        if viewer.showingFullDisplay {
            Button("Exit Full Screen", systemImage: "arrow.down.right.and.arrow.up.left") {
                viewer.sessionWindow?.toggleFullScreen(nil)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if viewer.session.connectionState.isConnected {
                HStack {
                    Toggle(isOn: $viewer.observe) {
                        Label("Observe Only", systemImage: "eye")
                    }.toggleStyle(.button).help("Pause keyboard and pointer input")
                    dragHandle
                    exitFullScreen
                    StreamInfo(viewer: viewer)
                    Menu {
                        Button("Refresh Screen") { viewer.session.refreshRemoteDisplay() }
                        Button("Reconnect This Viewer") { viewer.reconnect() }
                            .disabled(viewer.starting)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    } primaryAction: {
                        viewer.session.refreshRemoteDisplay()
                    }
                    .help("Refresh the screen. Open the menu to reconnect this viewer.")
                    .accessibilityLabel("Refresh Screen")
                    Menu {
                        Toggle("Share Clipboard", isOn: $viewer.shareClipboard)
                            .disabled(viewer.observe)
                        if viewer.node.nodeSystem == .linux {
                            Toggle("Use Terminal Shortcuts for ⌘C and ⌘V", isOn: $viewer.terminalShortcuts)
                                .disabled(viewer.observe)
                        }
                        if let status = viewer.clipboardStatus { Text(status) }
                        Divider()
                        Button("Send Clipboard", systemImage: "arrow.up.doc.on.clipboard") {
                            viewer.transferClipboard(paste: true)
                        }.disabled(!viewer.canSendClipboard)
                        Button("Copy from Remote", systemImage: "document.on.clipboard") {
                            viewer.transferClipboard(paste: false)
                        }.disabled(!viewer.canCopyRemote)
                    } label: { Label("Clipboard", systemImage: "clipboard") }
                    .help(viewer.node.nodeSystem == .linux
                          ? "Share text while this viewer is active. Use ⌘⇧C and ⌘⇧V in terminals, or enable Terminal Shortcuts here."
                          : "Share the clipboard while this viewer is active")
                    Button("Disconnect", systemImage: "xmark.circle") { viewer.disconnect() }
                }.padding(.horizontal, 12)
                Divider()
                if let message = viewer.message { Text(message).textSelection(.enabled) }
                RemoteCanvas(viewer: viewer, observe: viewer.observe || viewer.awaitingPicture,
                             video: viewer.session.isHighPerformanceMode)
                    .overlay {
                        if viewer.awaitingPicture {
                            ZStack {
                                Color(red: 0.045, green: 0.068, blue: 0.11)
                                VStack(spacing: 14) {
                                    NodeIcon(node: viewer.node, side: 58)
                                    ProgressView("Loading the full desktop…")
                                    Button("Refresh Screen") { viewer.session.refreshRemoteDisplay() }
                                }.environment(\.colorScheme, .dark)
                            }
                        }
                    }
                    .overlay(alignment: .top) {
                        if let hint = viewer.session.displayRecoveryMessage ?? recoveryHint ?? viewer.clipboardHint {
                            Text(hint).font(.callout).padding(10)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                                .padding(8).allowsHitTesting(false)
                        }
                    }
            } else if let start = recoveryStart {
                HStack {
                    dragHandle
                    exitFullScreen
                }.padding(.horizontal, 12)
                ConnectionRecovery(node: viewer.node,
                    started: start, nextRetry: viewer.waitingForMac ? viewer.nextWait : viewer.session.nextRetryAt,
                    phase: viewer.session.connectionPhaseDescription ?? "Connecting…",
                    retry: {
                        if viewer.waitingForMac { viewer.retrySavedLogin() }
                        else { viewer.session.retryNow() }
                    }, cancel: { viewer.disconnect() })
            } else {
                if viewer.showingFullDisplay {
                    HStack {
                        dragHandle
                        exitFullScreen
                    }.padding(.horizontal, 12)
                    Divider()
                }
                Spacer()
                Group {
                VStack(spacing: 12) {
                    NodeIcon(node: viewer.node, side: 64)
                    Text(viewer.node.displayName).font(.title2.weight(.semibold))
                    Text("\(viewer.node.viewerMode.rawValue) · \(viewer.node.endpoint):\(String(viewer.node.viewerPort))")
                        .font(.caption).foregroundStyle(.secondary)
                    if viewer.restoring {
                        ProgressView("Checking saved login…").controlSize(.small)
                        Text("Only saved logins for this computer are used.").font(.caption).foregroundStyle(.secondary)
                    } else if viewer.starting || viewer.session.connectionState.isConnecting {
                        if case .reconnecting(let attempt, _) = viewer.session.connectionState {
                            ProgressView("Reconnecting · attempt \(attempt)").controlSize(.small)
                        } else {
                            ProgressView(viewer.session.connectionPhaseDescription ?? "Connecting…")
                                .controlSize(.small)
                        }
                        Button("Cancel Connection") { viewer.disconnect() }
                    } else if viewer.canRetrySavedLogin {
                        Button("Retry with Saved Login") { viewer.retrySavedLogin() }
                            .keyboardShortcut(.defaultAction).controlSize(.large)
                        HStack {
                            if viewer.canWaitForMac {
                                Button("Wait for Mac") { viewer.waitForMac() }
                                    .help("Try again for up to 15 minutes while this viewer stays open.")
                            }
                            Button("Edit Login") { viewer.editLogin() }
                        }
                    } else {
                        if let shell = viewer.shell {
                            ShellSignIn(access: shell)
                            Divider()
                            Text("Screen sharing").font(.headline)
                        }
                        TextField("Remote account", text: $viewer.username).textFieldStyle(.roundedBorder)
                        SecureField("Screen sharing password", text: $viewer.password).textFieldStyle(.roundedBorder)
                            .onSubmit { viewer.connect() }
                        if Vault.canRemember {
                            Toggle("Remember login in Keychain", isOn: $viewer.remember)
                                .help("Save the remote account and password after a successful connection.")
                        } else if viewer.shell == nil {
                            Text(Vault.loginNotice).font(.caption).foregroundStyle(.secondary)
                        }
                        HStack {
                            if viewer.savedLogin == .unavailable {
                                Button("Retry Keychain") { viewer.restore() }
                            }
                            Button("Connect") { viewer.connect() }.keyboardShortcut(.defaultAction).controlSize(.large)
                        }
                    }
                    if let message = viewer.connectionMessage, !viewer.waitingForMac {
                        Text(message).foregroundStyle(.red).textSelection(.enabled).multilineTextAlignment(.center)
                    }
                    else if viewer.session.connectionState == .disconnected { Text("Disconnected").foregroundStyle(.secondary) }
                }.frame(maxWidth: 330).padding(16)
                }
                .modifier(SignInLayout())
                Spacer()
            }
        }
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
        .onChange(of: [viewer.session.framebufferWidth, viewer.session.framebufferHeight]) { _, _ in
            viewer.updateMotion()
        }
        .onChange(of: viewer.session.connectionState.isConnected && !viewer.awaitingPicture,
                   initial: true) { _, active in
            viewer.clipboardConnectionChanged(active)
        }
    }
}

private struct MotionStatus: View {
    @ObservedObject var video: MotionVideo
    var body: some View {
        Text(video.status).font(.callout)
        if video.canRetry {
            Button("Retry Linux video") { video.retry() }
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text(video.statistics).font(.caption.monospacedDigit())
            }
        }
        Divider()
        Text("VNC connection").font(.caption.bold())
    }
}

struct StreamInfo: View {
    @ObservedObject var viewer: Viewer
    @State private var open = false
    @State private var detail = ""
    var body: some View {
        Button { open.toggle() } label: { Image(systemName: "waveform.path.ecg") }
            .help("Stream statistics").accessibilityLabel("Stream statistics")
            .popover(isPresented: $open) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Stream statistics").font(.headline)
                    Text(viewer.node.usesMacMotion ? "Adaptive motion" : viewer.node.effectiveProfile.rawValue)
                    if let video = viewer.motionVideo { MotionStatus(video: video) }
                    if viewer.session.displayRefreshCount > 0 {
                        Text("Screen refreshes \(viewer.session.displayRefreshCount) · Automatic display reconnects \(viewer.session.displayReconnectCount)")
                            .font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                    if viewer.node.viewerMode == .ssh {
                        Text("SSH to \(viewer.node.shellAddress) • Desktop port \(String(viewer.node.viewerPort))")
                        if let peer = viewer.shell?.connectedPeer {
                            TailnetPathLabel(address: peer, source: viewer.shell?.connectedSource)
                            NetworkChoiceDetail(peer: peer, source: viewer.shell?.connectedSource)
                        }
                    } else if let peer = viewer.session.connectedPeerAddress {
                        Text("Connected to \(peer)")
                        TailnetPathLabel(address: peer, source: viewer.session.connectedLocalAddress)
                        NetworkChoiceDetail(peer: peer, source: viewer.session.connectedLocalAddress)
                    }
                    if let reason = viewer.session.highPerformanceFallbackReason {
                        Text("Using standard streaming. " + reason)
                            .font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                    Text(detail.isEmpty ? "Measuring…" : detail).font(.caption.monospacedDigit())
                }.padding().frame(minWidth: 235)
                .task {
                    var previous: (Date, UInt64, UInt64)?
                    while !Task.isCancelled && viewer.session.connectionState.isConnected {
                        if let sample = await viewer.session.currentStatistics() {
                            let t = sample.transport
                            let count = t.isHighPerformanceMode ? sample.framesDecoded : t.framebufferUpdateCount
                            let bytes = t.framebufferBytesReceived + t.mediaBytesReceived
                            if let (date, oldCount, oldBytes) = previous {
                                let seconds = sample.capturedAt.timeIntervalSince(date)
                                if seconds > 0, bytes >= oldBytes, count >= oldCount {
                                    let rate = Double(count-oldCount)/seconds
                                    let mbps = Double(bytes-oldBytes)*8/seconds/1_000_000
                                    let mode = t.isHighPerformanceMode ? "Decoded frames/s" : "Framebuffer updates/s"
                                    let delivery: String
                                    switch t.framebufferDelivery {
                                    case .requested: delivery = "On demand"
                                    case .continuous: delivery = "Continuous updates"
                                    case .paced:
                                        delivery = t.requestRate.map { "Requests ahead at up to \($0)/s" } ?? "Requests ahead"
                                    case .appleAutomatic: delivery = "Apple automatic updates"
                                    case .appleMedia: delivery = "Apple media stream"
                                    }
                                    let reused = t.encodingUsage.first { $0.encoding == .copyRect }?.rectangles ?? 0
                                    var lines = [delivery,
                                        String(format: "%@: %.1f", mode, rate),
                                        String(format: "Media and framebuffer: %.2f Mbit/s", mbps)]
                                    if t.preRequestedUpdates > 0 {
                                        lines.append("Requests sent ahead: \(t.preRequestedUpdates)")
                                        lines.append("Peak request target: \(t.peakRequestRate)/s")
                                    }
                                    if t.inputRequests > 0 {
                                        lines.append("Refreshes paired with input: \(t.inputRequests)")
                                    }
                                    if t.continuousPauses > 0 {
                                        lines.append("Streaming pauses for input: \(t.continuousPauses)")
                                    }
                                    if reused > 0 {
                                        lines.append("CopyRect regions reused: \(reused)")
                                        lines.append("Pixels moved: \(t.copyRectPixels.formatted())")
                                    }
                                    detail = lines.joined(separator: "\n")
                                }
                            }
                            previous = (sample.capturedAt,count,bytes)
                        }
                        do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    }
                }
            }
    }
}
