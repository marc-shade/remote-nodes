import AppKit
import CryptoKit
import Foundation
import NodeSSH
import SwiftUI

/// Host keys are public. Each account, password and device identity stays in the
/// application's private Keychain domain, outside the widget's app group.
enum HostKeys {
    private static func key(_ host: String, _ port: UInt16) -> String {
        "ssh.fingerprint/\(host.lowercased())/\(port)"
    }
    static func stored(host: String, port: UInt16, defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: key(host, port))
    }

    @MainActor static func verify(_ fingerprint: String, host: String, port: UInt16,
                                  defaults: UserDefaults = .standard,
                                  confirm: () async throws -> Bool) async throws {
        let record = key(host, port)
        if let known = defaults.string(forKey: record) {
            guard known == fingerprint else { throw SSHFailure.keyChanged }
            return
        }
        guard try await confirm() else { throw SSHFailure.untrusted }
        try Task.checkCancellation()
        // A second window may have approved a different key while this sheet was open.
        if let concurrent = defaults.string(forKey: record), concurrent != fingerprint { throw SSHFailure.keyChanged }
        defaults.set(fingerprint, forKey: record)
        guard defaults.string(forKey: record) == fingerprint else { throw SSHFailure.untrusted }
    }

    @MainActor static func forget(host: String, port: UInt16, matching fingerprint: String,
                                  defaults: UserDefaults = .standard) {
        if stored(host: host, port: port, defaults: defaults) == fingerprint {
            defaults.removeObject(forKey: key(host, port))
        }
    }
}

struct HostTrustControls: View {
    let host: String
    let port: UInt16?
    @State private var pending: String?
    var body: some View {
        if let port, let pin = HostKeys.stored(host: host, port: port) {
            LabeledContent("SSH host key") {
                Text(pin).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            Button("Forget Host Key…", role: .destructive) { pending = pin }
                .alert("Forget this SSH host key?", isPresented: Binding(get: { pending != nil },
                       set: { if !$0 { pending = nil } }), presenting: pending) { previous in
                    Button("Forget Key", role: .destructive) {
                        HostKeys.forget(host: host, port: port, matching: previous)
                        pending = nil
                    }
                    Button("Cancel", role: .cancel) { pending = nil }
                } message: { _ in
                    Text("This takes effect immediately for all cards using \(host) on port \(String(port)). Verify the replacement with the administrator before reconnecting. Saved logins won’t be reused with a different key.")
                }
        }
    }
}

@MainActor final class ShellAccess: ObservableObject {
    let node: Node
    weak var window: SessionWindow?
    @Published var account = ""
    @Published var phrase = String()
    @Published var remember = false
    @Published var usingKey = false
    @Published private(set) var publicKey: String?
    @Published private(set) var note: String?
    private var state = SavedLoginState.missing
    private var restored: Login?
    private(set) var verifiedFingerprint: String?
    private var current: UUID?
    private var prompt: NSAlert?
    private var prepared: (SSHEndpoint, SSHMethod, Login, SavedLoginState.Change)?
    private var requiredFingerprint: String?
    private var active: SSHConnection?
    var connectedSource: String? { active?.localIP }
    var connectedPeer: String? { active?.peerIP }
    private var deviceKey: Curve25519.Signing.PrivateKey?

    init(node: Node) { self.node = node }
    var hasRestoredLogin: Bool { restored != nil && (!usingKey || deviceKey != nil) }

    func loadRemembered() async {
        guard Vault.canRemember else { return }
        let node = node
        do {
            let pair = try await Task.detached {
                let login = try Vault.read(node, service: .secureShell)
                let identity = try Vault.deviceIdentity(for: node)
                return (login, identity)
            }.value
            try Task.checkCancellation()
            if let data = pair.1 { try useIdentity(data) }
            if let login = pair.0 {
                restored = login
                account = login.user
                phrase = login.password
                usingKey = login.useDeviceKey == true
                remember = true
                state = .loaded
            }
        } catch {
            guard !Task.isCancelled else { return }
            state = .unavailable
            note = "SSH Keychain access failed. You can still sign in once. " + error.localizedDescription
        }
    }

    private func useIdentity(_ data: Data) throws {
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: data)
        publicKey = SSHHostKey.publicLine(for: key)
        deviceKey = key
    }

    func createKey() {
        guard deviceKey == nil, active == nil else { return }
        do {
            let key = Curve25519.Signing.PrivateKey()
            try Vault.addDeviceIdentity(key.rawRepresentation, to: node)
            try useIdentity(key.rawRepresentation)
            usingKey = true
            note = nil
        } catch { note = "Couldn’t create the device key. " + error.localizedDescription }
    }

    /// Snapshot the form once for this session's own reconnects. Never re-use a
    /// restored secret after the pin was removed or changed in another window.
    func prepare(screenFingerprint: String? = nil) throws {
        let user = account.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = try SSHEndpoint(host: node.endpoint, port: node.sshPort ?? 22, account: user)
        let known = HostKeys.stored(host: target.host, port: target.port)
        if (restored != nil && restored?.hostFingerprint != known) ||
            (screenFingerprint != nil && screenFingerprint != known) {
            clear()
            throw SSHFailure.keyChanged
        }
        let method: SSHMethod
        if usingKey {
            guard let deviceKey else { throw LauncherError("Create a device key or choose Password.") }
            method = .deviceKey(deviceKey)
        } else {
            guard !phrase.isEmpty else { throw LauncherError("Enter the SSH password for this account.") }
            method = .password(phrase)
        }
        var login = Login(user: user, password: usingKey ? String() : phrase)
        login.useDeviceKey = usingKey
        let unchanged = restored.map {
            $0.user == login.user && $0.password.utf8.elementsEqual(login.password.utf8) &&
            ($0.useDeviceKey == true) == usingKey
        } ?? false
        let saveState: SavedLoginState = state == .loaded && !unchanged ? .edited : state
        requiredFingerprint = screenFingerprint ?? restored?.hostFingerprint
        prepared = (target, method, login, saveState.change(remember: remember))
        verifiedFingerprint = nil
    }

    func connect(_ transport: SSHConnection, purpose: SSHChannelPurpose) async throws {
        try Task.checkCancellation()
        guard let (target, method, login, change) = prepared else { throw SSHFailure.auth }
        cancelConnection()
        let request = UUID()
        current = request
        active = transport
        do {
            let backup = node.sshBackup
            let route = try await DesktopRoute.plan(
                host: target.host, overSSH: true, pin: node.tailnetPin, backup: backup,
                primaryKey: HostKeys.stored(host: target.host, port: target.port),
                backupKey: backup.flatMap { HostKeys.stored(host: $0.address, port: target.port) })
            let alternate = backup.flatMap { route?.required == true && route?.address == $0.address ? $0.address : nil }
            let dial = try SSHEndpoint(host: alternate ?? target.host, port: target.port, account: target.account)
            try Task.checkCancellation()
            guard current == request, active === transport else { throw SSHFailure.closed }
            try await transport.connect(to: dial, method: method, purpose: purpose,
                                        localAddress: route?.binding,
                                        dialFailed: { route?.failedDial() }) { [weak self] key in
                guard let self else { throw SSHFailure.closed }
                try await self.validate(key, target: target, request: request, alternate: alternate)
            }
            try Task.checkCancellation()
            guard current == request, let pin = verifiedFingerprint,
                  pin == HostKeys.stored(host: target.host, port: target.port) else { throw SSHFailure.untrusted }
            var accepted = login
            accepted.hostFingerprint = pin
            do {
                try await Vault.apply(change, login: accepted, for: node, service: .secureShell)
                guard current == request else { throw CancellationError() }
                state = state.after(change)
                restored = state == .loaded ? accepted : nil
                prepared = (target, method, accepted, .keep)
                note = nil
            } catch {
                if Task.isCancelled || current != request { throw CancellationError() }
                note = "Connected, but the SSH login couldn’t be updated in Keychain. " + error.localizedDescription
            }
        } catch {
            if current == request { cancelConnection() }
            transport.close()
            throw error
        }
    }

    private func validate(_ key: SSHHostKey, target: SSHEndpoint, request: UUID, alternate: String?) async throws {
        guard current == request else { throw SSHFailure.closed }
        if let previous = verifiedFingerprint ?? requiredFingerprint ?? restored?.hostFingerprint {
            guard previous == key.fingerprint,
                  HostKeys.stored(host: target.host, port: target.port) == previous else { throw SSHFailure.keyChanged }
        }
        if let alternate {
            guard Tailnet.matchingTrust(HostKeys.stored(host: target.host, port: target.port),
                                        HostKeys.stored(host: alternate, port: target.port),
                                        presented: key.fingerprint) else { throw SSHFailure.keyChanged }
            verifiedFingerprint = key.fingerprint
            return
        }
        try await HostKeys.verify(key.fingerprint, host: target.host, port: target.port) {
            guard let parent = self.window, self.current == request,
                  parent.isVisible, parent.attachedSheet == nil else { throw SSHFailure.untrusted }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Verify \(self.node.shellAddress)"
            alert.informativeText = "Compare this SSH host fingerprint with one you obtained independently.\n\n\(key.fingerprint)\n\nOnly trust this computer if they match. No SSH login has been sent."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Trust and Connect")
            self.prompt = alert
            let confirmed = await alert.beginSheetModal(for: parent)
            if self.prompt === alert { self.prompt = nil }
            return confirmed == .alertSecondButtonReturn && self.current == request
        }
        guard current == request else { throw SSHFailure.closed }
        verifiedFingerprint = key.fingerprint
    }

    func openVideoChannel() async throws -> SSHConnection {
        guard let active, let request = current, let target = prepared?.0,
              let pin = verifiedFingerprint,
              HostKeys.stored(host: target.host, port: target.port) == pin else {
            throw SSHFailure.untrusted
        }
        let video = try await active.openVideoChannel()
        guard !Task.isCancelled, current == request, active === self.active,
              verifiedFingerprint == pin, HostKeys.stored(host: target.host, port: target.port) == pin else {
            video.close()
            throw SSHFailure.untrusted
        }
        return video
    }

    func cancelConnection() {
        current = nil
        if let prompt, let parent = prompt.window.sheetParent { parent.endSheet(prompt.window, returnCode: .cancel) }
        prompt = nil
        active?.close()
        active = nil
    }

    func clear() {
        cancelConnection()
        account = ""
        phrase = String()
        prepared = nil
        requiredFingerprint = nil
        restored = nil
        verifiedFingerprint = nil
        state = .missing
        remember = false
        deviceKey = nil
        publicKey = nil
        usingKey = false
    }
}

struct ShellSignIn: View {
    @ObservedObject var access: ShellAccess
    @State private var confirming = false

    var body: some View {
        Text("SSH sign-in").font(.headline)
        TextField("SSH account", text: $access.account).textFieldStyle(.roundedBorder)
        if Vault.canRemember {
            Picker("Sign in with", selection: $access.usingKey) {
                Text("Password").tag(false)
                Text("Device Key").tag(true)
            }.pickerStyle(.segmented)
        }
        if access.usingKey {
            if let key = access.publicKey {
                DisclosureGroup("Public key") {
                    Text("Authorize this public key on the remote account before connecting.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(key).textSelection(.enabled).font(.system(.caption, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Button("Create SSH Key…") { confirming = true }
                    .alert("Create a device key in Keychain?", isPresented: $confirming) {
                        Button("Create Key") { access.createKey() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("This creates an Ed25519 key for this card on this Mac. The private key stays in Keychain. You’ll need to authorize the public key on the remote computer yourself.")
                    }
            }
        } else {
            SecureField("SSH password", text: $access.phrase).textFieldStyle(.roundedBorder)
        }
        if Vault.canRemember {
            Toggle(access.usingKey ? "Remember SSH account and key choice" : "Remember SSH login in Keychain",
                   isOn: $access.remember)
        } else {
            Text(Vault.loginNotice).font(.caption).foregroundStyle(.secondary)
        }
        if let note = access.note { Text(note).font(.callout).foregroundStyle(.orange) }
    }
}
