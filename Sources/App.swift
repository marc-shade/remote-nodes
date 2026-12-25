import AppKit
import SwiftUI
import WidgetKit

struct LauncherError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor final class NodeStore: ObservableObject {
    @Published var catalog = Catalog(nodes: [])
    @Published var sheet: NodeSheet?
    @Published var search = ""
    @Published var error: String?
    @Published var categoryEditor: CategoryEditorRequest?
    @Published var revealCategory: String?
    var clearSearchField: (() -> Void)?
    private let catalogFile: URL?
    #if !RN_LOCAL_INSTALL
    private let requestReload: (String) -> Void
    #endif
    private var writable = true
    init(catalogFile: URL? = nil, requestReload: ((String) -> Void)? = nil) {
        self.catalogFile = catalogFile
        #if !RN_LOCAL_INSTALL
        self.requestReload = requestReload ?? { WidgetCenter.shared.reloadTimelines(ofKind: $0) }
        #endif
        do { catalog = try Catalog.read(from: catalogFile) }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile { catalog = Catalog(nodes: []) }
        catch { writable = false; self.error = "Could not read the computer list. \(error.localizedDescription)" }
    }
    func clearSearch() {
        search = ""
        clearSearchField?()
    }
    func publish(_ next: Catalog) throws {
        guard writable else { throw LauncherError("Repair the unreadable catalog before saving changes.") }
        var copy = next
        copy.page = copy.currentWidgetPage
        if copy.arrangement != nil { copy.arrangement = copy.computerArrangement }
        #if RN_LOCAL_INSTALL
        try copy.save(to: catalogFile)
        catalog = copy
        #else
        // Reconcile the inactive custom order too. New computers append and
        // removed computers cannot reappear when switching back to Custom.
        if copy.widgetLayout != nil { copy.widgetLayout = copy.resolvedWidgetLayout }
        let computersChanged = copy.nodes != catalog.nodes
        let widgetChanged = computersChanged || copy.page != catalog.page ||
            copy.resolvedWidgetLayout.mode != catalog.resolvedWidgetLayout.mode ||
            copy.widgetNodes != catalog.widgetNodes
        try copy.save(to: catalogFile)
        catalog = copy
        if widgetChanged { requestReload("RemoteNodes") }
        if computersChanged { requestReload("RemoteNodesFavorite") }
        #endif
    }

    func saveWidgetLayout(_ draft: WidgetLayout) throws {
        var next = catalog
        next.widgetLayout = draft.reconciled(with: next.nodes)
        guard next.widgetLayout != catalog.resolvedWidgetLayout else { return }
        try publish(next)
    }

    func changeArrangement(_ edit: (inout ComputerArrangement) throws -> Void) throws {
        var next = catalog
        let current = next.computerArrangement
        var modified = current
        try edit(&modified)
        guard modified != current else { return }
        next.arrangement = modified
        try publish(next)
    }

    func organize(_ edit: (inout ComputerArrangement) -> Void) {
        do { try changeArrangement(edit) }
        catch { self.error = "Couldn’t save the computer layout. " + error.localizedDescription }
    }

    func moveCard(_ id: UUID, to target: ComputerArrangement.Destination) {
        organize { $0.move(id, to: target, nodes: catalog.nodes) }
    }
    func save(_ node: Node) throws {
        var next = catalog
        guard let i = next.nodes.firstIndex(where: { $0.id == node.id }) else {
            next.nodes.append(node)
            try publish(next)
            return
        }
        let old = next.nodes[i]
        next.nodes[i] = node
        try publish(next)
        do {
            guard Vault.canRemember else { return }
            let changedSSH = old.endpoint != node.endpoint || (old.sshPort ?? 22) != (node.sshPort ?? 22)
            if old.endpoint != node.endpoint || old.viewerPort != node.viewerPort || old.viewerMode != node.viewerMode ||
                    (old.viewerMode == .ssh && changedSSH) { try Vault.forget(old) }
            if changedSSH { try Vault.forget(old, service: .secureShell) }
        } catch {
            self.error = "The computer was saved. Its previous login could not be removed from Keychain. " + error.localizedDescription
        }
    }
    func remove(_ node: Node) throws {
        var next = catalog; next.nodes.removeAll { $0.id == node.id }
        if Vault.canRemember {
            try Vault.forgetViewerLogins(node)
            try Vault.forget(node, service: .deviceIdentity)
        }
        try publish(next)
    }
}
@main @MainActor final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
    lazy var store = NodeStore()
    private var window: NSWindow?
    private enum SessionKind: String {
        case desktop, terminal

        func destination(for node: Node) -> SessionDestination {
            switch self {
            case .desktop:
                return .viewer(node.endpoint, node.viewerPort, node.viewerMode, node.viewerMode == .ssh ? node.shellAddress : nil)
            case .terminal:
                return .ssh(node.shellAddress)
            }
        }
    }

    private enum SessionDestination: Equatable, CustomStringConvertible {
        case viewer(String, UInt16, ViewerMode, String?)
        case ssh(String)

        var description: String {
            switch self {
            case let .viewer(host, port, mode, ssh):
                let address = host.contains(":") ? "[\(host)]" : host
                return "\(address):\(port) (\(mode.rawValue))" + (ssh.map { " via " + $0 } ?? "")
            case let .ssh(host): return "SSH " + host
            }
        }
    }
    private struct SessionKey: Hashable {
        let nodeID: UUID
        let kind: SessionKind
        var placementName: String? { kind == .desktop ? nil : kind.rawValue }
    }
    private struct OpenSession {
        let window: SessionWindow
        let destination: SessionDestination
        let terminal: TerminalSession?
        let close: () -> Void
    }
    private var sessions: [SessionKey: OpenSession] = [:]
    private struct SessionGrouping {
        let host: SessionWindow
        let windows: [SessionWindow]
        let restoreFullScreen: Bool
        let display: NSScreen?
        var exiting: SessionWindow?
    }
    private var grouping: SessionGrouping?
    private var fullScreenTransitions = Set<ObjectIdentifier>()
    private var fallbackFrames = [ObjectIdentifier: NSRect]()
    private var openedURL = false
    var statusItem: NSStatusItem?
    var computersMenu: NSMenu?
    var searchItem: NSSearchToolbarItem?

    // Run the installation check before opening windows or handling launch URLs.
    #if RN_LOCAL_INSTALL
    private static func checkInstallation() throws {
        guard let info = Bundle.main.infoDictionary,
              let id = Bundle.main.bundleIdentifier, id == "com.2acrestudios.RemoteNodes.Local",
              let version = info["CFBundleShortVersionString"] as? String,
              let build = info["CFBundleVersion"] as? String,
              info["RNGroupIdentifier"] == nil, !Vault.canRemember,
              Node.launchScheme == "remotenodes-local" else {
            throw LauncherError("Unexpected local installation configuration.")
        }
        let directory = try Catalog.file().deletingLastPathComponent()
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let check = directory.appendingPathComponent("check-\(UUID().uuidString).json")
        let catalog = Catalog(nodes: [])
        try catalog.save(to: check)
        let readback = try Catalog.read(from: check)
        try manager.removeItem(at: check)
        guard readback == catalog else { throw LauncherError("The local catalog check failed.") }
        print("Remote Nodes Local \(version) (\(build)) | VNC + SSH | One-time sign-in")
    }
    #else
    private static func checkInstallation() throws {
        let bundle = Bundle.main
        guard let info = bundle.infoDictionary,
              let version = info["CFBundleShortVersionString"] as? String,
              let build = info["CFBundleVersion"] as? String,
              let plugIns = bundle.builtInPlugInsURL,
              let widget = Bundle(url: plugIns.appendingPathComponent("RemoteNodesWidget.appex")),
              widget.bundleIdentifier == (bundle.bundleIdentifier ?? "") + ".Widget",
              widget.object(forInfoDictionaryKey: "CFBundleVersion") as? String == build,
              widget.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version,
              let executable = widget.executableURL, FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw LauncherError("Remote Nodes and its widget are missing or have mismatched versions.")
        }
        guard let group = info["RNGroupIdentifier"] as? String,
              group == widget.object(forInfoDictionaryKey: "RNGroupIdentifier") as? String,
              try Catalog.file().isFileURL else { throw LauncherError("The widget group is unavailable.") }
        let desktop = "VNC + SSH"
        print("Remote Nodes \(version) (\(build)) | Widget \(build) | \(desktop)")
    }

    #endif
    static func main() {
        if CommandLine.arguments.dropFirst().elementsEqual(["--check-installation"]) {
            do { try checkInstallation(); return }
            catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1) }
        }
        let app = NSApplication.shared
        let delegate = App()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // A launch URL can show the first viewer before didFinishLaunching.
        // AppKit adds the viewer to the Window menu when it orders the window in.
        installMenus()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A previously installed widget may still have the old catalog order
        // cached. Read the current order on launch without rewriting the list.
        #if !RN_LOCAL_INSTALL
        WidgetCenter.shared.reloadTimelines(ofKind: "RemoteNodes")
        #endif
        DispatchQueue.main.async { if !self.openedURL { self.showList() } }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // A reopen event can accompany activating a viewer or one of its menus.
        // Keep the selected desktop key so its pending copy or paste can finish.
        if flag, let current = sender.keyWindow ?? sender.mainWindow,
           sessions.contains(where: { $0.key.kind == .desktop && $0.value.window.visibleSessionWindow === current }) {
            return false
        }
        showList()
        return false
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        openRoutes(urls)
    }
    func openRoutes(_ urls: [URL]) {
        if urls.isEmpty { showList(); return }
        for url in urls where url.scheme == Node.launchScheme {
            guard url.user == nil, url.password == nil, url.port == nil,
                  url.query == nil, url.fragment == nil else { continue }
            guard ["list", "open", "terminal", "control", "page"].contains(url.host ?? "") else { continue }
            openedURL = true
            let parts = url.pathComponents.filter { $0 != "/" }
            switch (url.host, parts.count) {
            case ("open", 1), ("control", 1), ("terminal", 1), ("rdp", 1):
                guard let node = store.catalog.nodes.first(where: { $0.id == UUID(uuidString: parts[0]) }) else {
                    store.error = "This computer is no longer in the launcher."; showList(); continue
                }
                switch url.host {
                case "terminal": openTerminal(node)
                case "control": connect(node)
                default: openPreferred(node)
                }
            case ("page", 1):
                guard let page = Int(parts[0]), (0..<store.catalog.pages).contains(page) else { continue }
                var catalog = store.catalog; catalog.page = page
                do { try store.publish(catalog) } catch { store.error = error.localizedDescription; showList() }
            case ("list", 0): showList()
            default: continue
            }
        }
    }
    private func present(_ w: NSWindow) {
        if w.isMiniaturized { w.deminiaturize(nil) }
        if let group = w.tabGroup, group.windows.count > 1 { group.selectedWindow = w }
        w.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    private func makeWindow(_ title: String, size: NSSize) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(origin: .zero,size: size),styleMask: [.titled,.closable,.resizable,.miniaturizable],backing: .buffered,defer: false)
        w.title = title; w.isReleasedWhenClosed = false; w.center(); return w
    }
    func openPreferred(_ node: Node) {
        switch node.primaryAction {
        case .desktop: connect(node)
        case .terminal: openTerminal(node)
        }
    }


    private func createSession(_ node: Node, kind: SessionKind, title: String) -> (SessionKey, SessionWindow)? {
        let key = SessionKey(nodeID: node.id, kind: kind)
        if let current = sessions[key] {
            let destination = kind.destination(for: node)
            guard current.destination == destination else {
                store.error = "The open session uses \(current.destination). The saved destination is \(destination). To switch, select “\(current.window.title)” in the Window menu, close it, then open this session again."
                showList()
                return nil
            }
            present(current.window.visibleSessionWindow)
            return nil
        }
        let window = SessionWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 650),
                                   styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                   backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = title
        window.center()
        window.tabbingIdentifier = "RemoteNodes.Session"
        window.didDropWindow = { [weak self] window in self?.savePlacement(window) }
        window.useWindowedDragBehavior()
        return (key, window)
    }

    private func showSession<Content: View>(_ content: Content, node: Node, key: SessionKey, window: SessionWindow,
                                             terminal: TerminalSession? = nil, close: @escaping () -> Void) {
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        window.contentView = host
        window.contentMinSize = NSSize(width: key.kind == .terminal ? 520 : 500, height: 340)
        if WindowPlacement.restore(window, for: key.nodeID, kind: key.placementName) {
            fallbackFrames[ObjectIdentifier(window)] = window.frame
        }
        window.delegate = self
        sessions[key] = OpenSession(window: window, destination: key.kind.destination(for: node),
                                    terminal: terminal, close: close)
        present(window)
    }

    func connect(_ node: Node) {
        guard validHost(node.endpoint) else { store.error = "Edit \(node.displayName) to set its address."; showList(); return }
        guard let (key, w) = createSession(node, kind: .desktop, title: node.displayName) else { return }
        let model = Viewer(node: node)
        model.sessionWindow = w
        w.presentationChanged = { [weak model] in model?.showingFullDisplay = $0 }
        showSession(ViewerPane(viewer: model), node: node, key: key, window: w, close: model.close)
        if node.effectiveProfile == .accelerated {
            model.session.updateRemoteDisplaySize(viewSize: w.contentLayoutRect.size, displayScale: w.backingScaleFactor)
        }
        model.restore()
    }

    func openTerminal(_ node: Node) {
        guard validHost(node.sshEndpoint) else { store.error = "Enter a valid SSH host for \(node.displayName)."; showList(); return }
        guard let (key, w) = createSession(node, kind: .terminal, title: node.displayName + " · Terminal") else { return }
        let model = TerminalSession(node: node)
        model.sessionWindow = w
        w.presentationChanged = { [weak model] in model?.showingFullDisplay = $0 }
        showSession(TerminalPane(session: model), node: node, key: key, window: w, terminal: model, close: model.close)
    }


    private func savePlacement(_ window: NSWindow) {
        let key = ObjectIdentifier(window)
        guard grouping == nil, (window.tabbedWindows?.count ?? 0) < 2,
              (window as? SessionWindow)?.movingBetweenDisplays != true, !fullScreenTransitions.contains(key), fallbackFrames[key] != window.frame,
              let session = sessions.first(where: { $0.value.window === window })?.key else { return }
        fallbackFrames.removeValue(forKey: key)
        WindowPlacement.save(window, for: session.nodeID, kind: session.placementName)
    }
    func windowDidMove(_ notification: Notification) {
        if let w = notification.object as? NSWindow { savePlacement(w) }
    }
    func windowDidEndLiveResize(_ notification: Notification) {
        if let w = notification.object as? NSWindow { savePlacement(w) }
    }
    func windowWillEnterFullScreen(_ notification: Notification) {
        if let w = notification.object as? NSWindow { savePlacement(w); fullScreenTransitions.insert(ObjectIdentifier(w)) }
    }
    func windowDidExitFullScreen(_ notification: Notification) {
        if let w = notification.object as? SessionWindow { fullScreenTransitions.remove(ObjectIdentifier(w)); w.didLeaveFullScreen() }
        if let window = notification.object as? SessionWindow, grouping?.exiting === window {
            grouping?.exiting = nil
            DispatchQueue.main.async { self.finishGroupingSessions() }
        }
    }
    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        (window as? SessionWindow)?.failedToLeaveFullScreen()
        if grouping?.exiting === window {
            grouping = nil
            store.error = "macOS could not leave full screen for \(window.title). Exit full screen and group the sessions again."
            showList()
        }
    }
    func windowDidEnterFullScreen(_ notification: Notification) {
        (notification.object as? SessionWindow)?.collectionBehavior = [.fullScreenPrimary]
    }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        fullScreenTransitions.remove(ObjectIdentifier(window))
        (window as? SessionWindow)?.useWindowedDragBehavior()
    }
    private func confirmShellExit(_ windows: [OpenSession], quitting: Bool) -> Bool {
        let names = windows.compactMap { session -> String? in
            guard let terminal = session.terminal, terminal.hasTemporaryConnection else { return nil }
            return terminal.node.displayName
        }.sorted()
        guard !names.isEmpty else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = names.count == 1 ? "Close the temporary SSH shell?" : "Close \(names.count) temporary SSH shells?"
        alert.informativeText = "Disconnecting may end foreground jobs on \(names.joined(separator: ", "))."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: quitting ? "Disconnect and Quit" : "Disconnect")
        return alert.runModal() == .alertSecondButtonReturn
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        confirmShellExit(sessions.values.filter { $0.window === sender }, quitting: false)
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        confirmShellExit(Array(sessions.values), quitting: true) ? .terminateNow : .terminateCancel
    }
    func windowWillClose(_ notification: Notification) {
        if let w = notification.object as? NSWindow, let item = sessions.first(where: { $0.value.window === w }) {
            savePlacement(w); fallbackFrames.removeValue(forKey: ObjectIdentifier(w))
            fullScreenTransitions.remove(ObjectIdentifier(w))
            (w as? SessionWindow)?.leavePresentation()
            item.value.close(); sessions.removeValue(forKey: item.key)
            if grouping?.host === w || grouping?.exiting === w { grouping = nil }
        }
    }
    func applicationDidChangeScreenParameters(_ notification: Notification) {
        for session in sessions.values { session.window.displaysChanged() }
    }
    func applicationWillTerminate(_ notification: Notification) { for session in sessions.values { savePlacement(session.window); session.close() } }
    @objc func showList() {
        if window == nil {
            let w = makeWindow("All Computers", size: NSSize(width: 740,height: 490))
            w.tabbingMode = .disallowed
            w.contentMinSize = NSSize(width: 425, height: 310)
            w.toolbarStyle = .unified
            w.setFrameAutosaveName("RemoteNodes.Computers")
            installToolbar(on: w)
            w.contentView = NSHostingView(rootView: Launcher(store: store, open: openPreferred, desktop: connect, terminal: openTerminal))
            window = w
        }
        if let window { present(window) }
    }

    private var sessionWindows: [SessionWindow] {
        sessions.values.map(\.window).sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    var canGroupSessions: Bool {
        let windows = sessionWindows
        guard grouping == nil, windows.count > 1 else { return false }
        return (windows.first?.tabbedWindows?.count ?? 0) < windows.count
    }

    @objc func groupSessionWindows(_ sender: Any?) {
        guard canGroupSessions else { return }
        let windows = sessionWindows
        let host = NSApp.orderedWindows.lazy.compactMap { visible in
            windows.first { $0.visibleSessionWindow === visible }
        }.first ?? windows[0]
        windows.forEach(savePlacement)
        grouping = SessionGrouping(host: host, windows: windows,
                                   restoreFullScreen: host.visibleSessionWindow !== host || host.styleMask.contains(.fullScreen),
                                   display: host.visibleSessionWindow.screen)
        for window in windows {
            window.leavePresentation()
            if window.isMiniaturized { window.deminiaturize(nil) }
        }
        finishGroupingSessions()
    }

    private func finishGroupingSessions() {
        guard let request = grouping, request.exiting == nil else { return }
        let windows = request.windows.filter { w in sessions.values.contains { $0.window === w } }
        guard windows.count > 1, windows.contains(request.host) else { grouping = nil; return }
        // AppKit moves a full-screen group between Spaces asynchronously.
        // Wait for each delegate completion before moving any of its tabs.
        if let window = windows.first(where: { $0.styleMask.contains(.fullScreen) }) {
            let selected = window.tabGroup?.selectedWindow as? SessionWindow ?? window
            grouping?.exiting = selected
            selected.toggleFullScreen(nil)
            return
        }
        let host = request.host
        if request.restoreFullScreen, let display = request.display, host.screen != display {
            host.setFrameOrigin(NSPoint(x: display.frame.midX - host.frame.width / 2,
                                        y: display.frame.midY - host.frame.height / 2))
        }
        present(host)
        for window in windows where window !== host && !(host.tabbedWindows ?? []).contains(window) {
            host.addTabbedWindow(window, ordered: .above)
        }
        present(host)
        grouping = nil
        if request.restoreFullScreen { host.toggleFullScreen(nil) }
    }
}
