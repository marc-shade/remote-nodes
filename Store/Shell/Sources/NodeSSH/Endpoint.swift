import Foundation
import CryptoKit
import NIOSSH

public enum SSHFailure: LocalizedError, Equatable, Sendable {
    case endpoint, untrusted, keyChanged, noAuth, auth, disconnected, timeout, unsupported, slowClient, closed
    public var errorDescription: String? {
        switch self {
        case .endpoint: "Enter an SSH host, port and account."
        case .untrusted: "The SSH host key was not approved. No login was sent."
        case .keyChanged: "The SSH host key changed. Verify the new fingerprint independently before replacing the saved key."
        case .noAuth: "The server does not support this sign-in method."
        case .auth: "SSH sign-in failed. Check the account and sign-in method."
        case .disconnected: "The SSH connection closed."
        case .timeout: "The SSH server did not respond in time."
        case .unsupported: "The SSH server refused this session. Check terminal access or desktop forwarding permissions."
        case .slowClient: "The local client could not keep up. Reconnect to start a new session."
        case .closed: "This SSH session is already closed."
        }
    }
}

public struct SSHEndpoint: Equatable, Hashable, Sendable {
    public let host: String
    public let port: UInt16
    public let account: String

    public init(host: String, port: UInt16, account: String) throws {
        guard !host.isEmpty, host.utf8.count <= 253, port > 0, !account.isEmpty,
              account.utf8.count <= 255,
              !host.hasPrefix("-"), !host.contains("/"), !host.contains("@"),
              host.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              account.rangeOfCharacter(from: .controlCharacters) == nil else { throw SSHFailure.endpoint }
        self.host = host.lowercased()
        self.port = port
        self.account = account
    }
}

public enum SSHMethod: Sendable {
    case password(String)
    case deviceKey(Curve25519.Signing.PrivateKey)
}

public struct SSHHostKey: Sendable, Equatable {
    public let publicKey: String
    public let fingerprint: String
    public init(_ key: NIOSSHPublicKey) throws {
        let line = String(openSSHPublicKey: key)
        let fields = line.split(separator: " ")
        guard fields.count >= 2, let data = Data(base64Encoded: String(fields[1])) else { throw SSHFailure.untrusted }
        publicKey = line
        fingerprint = "SHA256:" + Data(SHA256.hash(data: data)).base64EncodedString()
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }

    public static func publicLine(for key: Curve25519.Signing.PrivateKey) -> String {
        String(openSSHPublicKey: NIOSSHPrivateKey(ed25519Key: key).publicKey)
    }
}

public enum SSHChannelPurpose: Sendable {
    case shell(columns: Int, rows: Int)
    /// The server always connects to its own loopback desktop. No client listener is created.
    case desktop(port: UInt16)
}
