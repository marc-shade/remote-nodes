import Foundation
import os
import NodeSSH
import RFBProtocol
import RFBTransport

/// An RFB session over one SSH direct-tcpip channel. This never creates a
/// local listening socket or silently switches the viewer to direct VNC.
final class ShellTunnel: RFBConnection, RFBReceiveProgress, Sendable {
    private let access: ShellAccess
    private let port: UInt16
    private let channel = SSHConnection()
    private let state = OSAllocatedUnfairLock(initialState: false)

    init(access: ShellAccess, port: UInt16) {
        self.access = access
        self.port = port
    }

    var lastReceiveUptimeNanoseconds: UInt64 { channel.lastReceiveUptimeNanoseconds }

    func connect() async throws {
        let start = state.withLock { started in
            if started { return false }
            started = true
            return true
        }
        guard start else { throw VNCProtocolError.connectionClosed }
        do { try await access.connect(channel, purpose: .desktop(port: port)) }
        catch { throw Self.map(error) }
    }

    func setDisconnectHandler(_ handler: (@Sendable (VNCProtocolError) -> Void)?) async {
        guard let handler else { channel.onDisconnect(nil); return }
        channel.onDisconnect { error in handler(Self.map(error)) }
    }

    func close() async { channel.close() }

    func read(exactly count: Int) async throws -> Data {
        do { return try await channel.read(exactly: count) }
        catch { throw Self.map(error) }
    }

    func read(upTo maxCount: Int) async throws -> Data {
        do { return try await channel.read(upTo: maxCount) }
        catch { throw Self.map(error) }
    }

    func send(_ data: Data) async throws {
        do { try await channel.send(data) }
        catch { throw Self.map(error) }
    }

    private static func map(_ error: Error) -> VNCProtocolError {
        guard let issue = error as? SSHFailure else { return .connectionClosed }
        switch issue {
        case .disconnected, .closed: return .connectionClosed
        case .timeout: return .timeout
        case .slowClient: return .ioError(issue.localizedDescription)
        case .auth, .noAuth, .untrusted, .keyChanged, .endpoint, .unsupported:
            return .authenticationFailed(issue.localizedDescription)
        }
    }
}
