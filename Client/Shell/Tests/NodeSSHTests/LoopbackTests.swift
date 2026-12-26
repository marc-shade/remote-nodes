import Foundation
import XCTest
import CryptoKit
@testable import NodeSSH

private struct TestService: Decodable {
    let ssh: UInt16
    let port: UInt16
    let fingerprint: String
    var address: SSHEndpoint { get throws { try .init(host: "127.0.0.1", port: ssh, account: "test") } }
}

private final class Loopback {
    let server = Process()
    let requests = Pipe()
    let replies = Pipe()
    let session = UUID().uuidString

    init() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let tool = try XCTUnwrap(["/opt/homebrew/bin/uv", "/usr/local/bin/uv",
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/uv").path]
            .first(where: FileManager.default.isExecutableFile), "Install uv for the isolated AsyncSSH test.")
        server.executableURL = URL(fileURLWithPath: tool)
        server.arguments = ["run", "--no-project", "--no-config", "--python", "3.13", "--script",
                            root.appendingPathComponent("Tests/loopback.py").path]
        server.environment = ["LANG": "en_US.UTF-8", "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                              "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", "RN_TEST_SESSION": session]
        server.standardInput = requests
        server.standardOutput = replies
        try server.run()
    }

    func next<T: Decodable>(_ type: T.Type) throws -> T {
        var data = Data()
        while let c = try replies.fileHandleForReading.read(upToCount: 1)?.first, c != 10 {
            data.append(c)
            if data.count > 4096 { throw SSHFailure.unsupported }
        }
        return try JSONDecoder().decode(type, from: data)
    }

    func counts(allow: String? = nil) throws -> [String:Int] {
        let payload = allow.map { ["allow":$0] } ?? [:]
        try requests.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(payload) + Data([10]))
        return try next([String:Int].self)
    }

    func shutdown() {
        requests.fileHandleForWriting.closeFile()
        server.waitUntilExit()
        XCTAssertEqual(server.terminationStatus, 0)
    }
}

final class LoopbackTests: XCTestCase, @unchecked Sendable {
    func testRoutedShellKeepsSourceAndDoesNotRetryFailedBinding() async throws {
        let service = try Loopback()
        defer { service.shutdown() }
        let details = try service.next(TestService.self)
        let host = try details.address
        let check: SSHConnection.VerifyHost = { presented in
            guard presented.fingerprint == details.fingerprint else { throw SSHFailure.keyChanged }
        }
        let blocked = SSHConnection()
        defer { blocked.close() }
        do {
            try await blocked.connect(to: host, method: .password(service.session),
                                      purpose: .shell(columns: 80, rows: 24),
                                      localAddress: "192.0.2.1", verifyHost: check)
            XCTFail("A missing required source cannot fall back to a different interface.")
        } catch {
            XCTAssertTrue(error is SSHFailure)
        }
        XCTAssertEqual(try service.counts()["password"], 0)
        let shell = SSHConnection()
        defer { shell.close() }
        try await shell.connect(to: host, method: .password(service.session),
                                purpose: .shell(columns: 80, rows: 24),
                                localAddress: "127.0.0.1", verifyHost: check)
        XCTAssertEqual(shell.peerIP, host.host)
        XCTAssertEqual(shell.localIP, "127.0.0.1")
        let size = try await shell.read(exactly: 6)
        XCTAssertEqual(size, Data("80x24\n".utf8))
        XCTAssertEqual(try service.counts()["password"], 1)
    }

    func testPrivateServices() async throws {
        let service = try Loopback()
        defer { service.shutdown() }
        let details = try service.next(TestService.self)
        let host = try details.address
        let check: SSHConnection.VerifyHost = { presented in
            guard presented.fingerprint == details.fingerprint else { throw SSHFailure.keyChanged }
        }
        let rejected = SSHConnection()
        do {
            try await rejected.connect(to: host, method: .password(service.session),
                purpose: .desktop(port: details.port)) { _ in throw SSHFailure.keyChanged }
            XCTFail("The client accepted a rejected SSH host.")
        } catch { XCTAssertEqual(error as? SSHFailure, .keyChanged) }
        XCTAssertEqual(try service.counts()["password"], 0)
        let shell = SSHConnection()
        defer { shell.close() }
        let limit = Task {
            try await Task.sleep(for: .seconds(15))
            shell.close()
        }
        defer { limit.cancel() }
        try await shell.connect(to: host, method: .password(service.session),
                                 purpose: .shell(columns: 91, rows: 32), verifyHost: check)
        let initial = try await shell.read(exactly: 6)
        XCTAssertEqual(initial, Data("91x32\n".utf8))
        shell.resize(columns: 130, rows: 50)
        let newSize = try await shell.read(exactly: 7)
        XCTAssertEqual(newSize, Data("130x50\n".utf8))
        let unicode = Data("Hello · こんにちは 🐾\n".utf8)
        try await shell.send(unicode)
        let reply = try await shell.read(exactly: unicode.count)
        XCTAssertEqual(unicode, reply)
        XCTAssertEqual(try service.counts()["password"], 1)

        let key = Curve25519.Signing.PrivateKey()
        let tunnel = SSHConnection()
        defer { tunnel.close() }
        let tunnelLimit = Task {
            try await Task.sleep(for: .seconds(12))
            tunnel.close()
        }
        defer { tunnelLimit.cancel() }
        _ = try service.counts(allow: SSHHostKey.publicLine(for: key))
        try await tunnel.connect(to: host, method: .deviceKey(key), purpose: .desktop(port: details.port), verifyHost: check)
        let payload = Data((0..<196617).map { UInt8(truncatingIfNeeded: $0) })
        try await tunnel.send(payload)
        let leading = try await tunnel.read(upTo: 23)
        XCTAssertTrue((1...23).contains(leading.count))
        let received = try await tunnel.read(exactly: payload.count - leading.count)
        XCTAssertEqual(leading + received, payload)
        XCTAssertGreaterThan(tunnel.lastReceiveUptimeNanoseconds, 0)
        let stats = try service.counts()
        XCTAssertEqual(stats["forward"], 1)
        XCTAssertGreaterThan(stats["key"] ?? 0, 0)

        let wait = Task { try await tunnel.read(exactly: 1) }
        wait.cancel()
        do { _ = try await wait.value; XCTFail("Cancelled read completed successfully") }
        catch { XCTAssertEqual(error as? SSHFailure, .closed) }
        tunnel.close()
        try await shell.send(unicode)
        let stillActive = try await shell.read(exactly: unicode.count)
        XCTAssertEqual(stillActive, unicode)
        shell.close()
        do { try await shell.send(unicode); XCTFail("Closed session sent data") }
        catch { XCTAssertEqual(error as? SSHFailure, .closed) }
    }
}
