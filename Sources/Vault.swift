import Foundation
import Security
import RFBProtocol
import RFBTransport

struct Login: Codable {
    let user: String
    let password: String
    var hostFingerprint: String?
    var useDeviceKey: Bool?
}

/// Permission to read an item and the choice to remember a login are separate.
/// A failed read leaves the saved item alone on a one-time connection.
enum SavedLoginState {
    case missing, unavailable, loaded, edited
    enum Change { case keep, save, forget }

    func change(remember: Bool) -> Change {
        switch (self, remember) {
        case (.loaded, true): return .keep
        case (_, true): return .save
        case (.loaded, false), (.edited, false): return .forget
        case (.missing, false), (.unavailable, false): return .keep
        }
    }

    func after(_ change: Change) -> Self {
        switch change {
        case .keep: return self
        case .save: return .loaded
        case .forget: return .missing
        }
    }
}

enum Vault {
    enum Service: String {
        case vnc = "com.2acrestudios.RemoteNodes.Direct.viewer"
        case secureShell = "com.2acrestudios.RemoteNodes.Direct.shell"
        case deviceIdentity = "com.2acrestudios.RemoteNodes.Direct.ed25519"
    }

    /// Only the provisioned app ID may own logins, never the widget catalog
    /// group. A developer build without an app ID supports one-time sign-in.
    private static let loginGroup: String? = {
        guard let task = SecTaskCreateFromSelf(nil),
              let name = Bundle.main.bundleIdentifier,
              let id = SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier" as CFString, nil) as? String,
              id.hasSuffix("." + name), id.count > name.count + 1,
              id != Bundle.main.object(forInfoDictionaryKey: "RNGroupIdentifier") as? String else { return nil }
        return id
    }()
    static var canRemember: Bool { loginGroup != nil }
    static let loginNotice = "This build supports one-time sign-in. Saving logins and device keys requires an app provisioning profile."

    private static func query(_ node: Node, service: Service) throws -> [CFString:Any] {
        guard let loginGroup else { throw LauncherError(loginNotice) }
        let base = [node.id.uuidString, node.endpoint.lowercased()] + (node.tailnetPin.map { ["Tailscale", $0.id] } ?? [])
        let shell = [String(node.sshPort ?? 22)]
        let account: [String]
        switch service {
        case .deviceIdentity: account = [node.id.uuidString]
        case .secureShell: account = base + shell
        case .vnc: account = base + [String(node.viewerPort), node.viewerMode.rawValue] + (node.viewerMode == .ssh ? shell : [])
        }
        return [kSecClass: kSecClassGenericPassword, kSecAttrService: service.rawValue,
                kSecAttrAccount: account.joined(separator: "/"), kSecUseDataProtectionKeychain: true,
                kSecAttrAccessGroup: loginGroup]
    }
    static func read(_ node: Node, service: Service = .vnc) throws -> Login? {
        var q = try query(node, service: service); q[kSecReturnData] = true
        var value: CFTypeRef?
        let result = SecItemCopyMatching(q as CFDictionary, &value)
        if result == errSecItemNotFound { return nil }
        try check(result)
        guard let data = value as? Data else { throw LauncherError("Invalid Keychain item.") }
        let login = try JSONDecoder().decode(Login.self, from: data)
        if service == .secureShell || (service == .vnc && node.viewerMode == .ssh) {
            guard let stamp = login.hostFingerprint,
                  stamp == HostKeys.stored(host: node.endpoint, port: node.sshPort ?? 22) else { return nil }
        }
        return login
    }
    static func forget(_ node: Node, service: Service = .vnc) throws {
        let code = SecItemDelete(try query(node, service: service) as CFDictionary)
        if code != errSecItemNotFound { try check(code) }
    }
    static func forgetViewerLogins(_ node: Node) throws {
        try forget(node)
        try forget(node, service: .secureShell)
    }
    static func addDeviceIdentity(_ bytes: Data, to node: Node) throws {
        var item = try query(node, service: .deviceIdentity)
        item[kSecValueData] = bytes
        item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        try check(SecItemAdd(item as CFDictionary, nil))
    }

    static func deviceIdentity(for node: Node) throws -> Data? {
        var item = try query(node, service: .deviceIdentity)
        item[kSecReturnData] = true
        var value: CFTypeRef?
        let code = SecItemCopyMatching(item as CFDictionary, &value)
        if code == errSecItemNotFound { return nil }
        try check(code)
        guard let data = value as? Data, data.count == 32 else {
            throw LauncherError("Invalid SSH key in Keychain.")
        }
        return data
    }

    static func save(_ login: Login, for node: Node, service: Service = .vnc) throws {
        let data = try JSONEncoder().encode(login)
        var q = try query(node, service: service)
        let code = SecItemUpdate(q as CFDictionary, [kSecValueData: data] as CFDictionary)
        if code == errSecItemNotFound {
            q[kSecValueData] = data; q[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            try check(SecItemAdd(q as CFDictionary, nil))
        } else { try check(code) }
    }
    static func apply(_ change: SavedLoginState.Change, login: Login, for node: Node,
                      service: Service = .vnc) async throws {
        guard change != .keep else { return }
        try Task.checkCancellation()
        try await Task.detached {
            switch change {
            case .save: try save(login, for: node, service: service)
            case .forget: try forget(node, service: service)
            case .keep: break
            }
        }.value
    }
    private static func check(_ code: OSStatus) throws {
        if code != errSecSuccess { throw LauncherError(SecCopyErrorMessageString(code, nil) as String? ?? "Keychain error \(code)") }
    }
}
