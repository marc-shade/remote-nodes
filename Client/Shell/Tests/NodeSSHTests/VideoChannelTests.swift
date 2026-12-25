import Foundation
import XCTest
import NodeSSH

private struct VideoService: Decodable {
    let ssh: UInt16
    let port: UInt16
    let fingerprint: String
}

private final class VideoLoopback {
    let process = Process()
    let input = Pipe()
    let output = Pipe()
    let session = UUID().uuidString

    init() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let tool = try XCTUnwrap(["/opt/homebrew/bin/uv", "/usr/local/bin/uv",
            home.appendingPathComponent(".local/bin/uv").path].first(where: FileManager.default.isExecutableFile))
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = ["run", "--no-project", "--no-config", "--python", "3.13", "--script",
                             tests.appendingPathComponent("video_loopback.py").path]
        process.environment = ["LANG": "en_US.UTF-8", "HOME": home.path,
                               "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", "RN_TEST_SESSION": session]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
    }

    func next<T: Decodable>(_ type: T.Type) throws -> T {
        var data = Data()
        while let byte = try output.fileHandleForReading.read(upToCount: 1)?.first, byte != 10 {
            guard data.count < 4096 else { throw SSHFailure.unsupported }
            data.append(byte)
        }
        return try JSONDecoder().decode(type, from: data)
    }

    @discardableResult
    func counts(_ mode: String? = nil) throws -> [String:Int] {
        let request = mode.map { ["mode": $0] } ?? [:]
        try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(request) + Data([10]))
        return try next([String:Int].self)
    }

    func waitFor(_ key: String, _ expected: Int) async throws {
        for _ in 0..<100 {
            if try counts()[key] == expected { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(try counts()[key], expected, key)
        throw SSHFailure.timeout
    }

    func shutdown() {
        input.fileHandleForWriting.closeFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }
}

final class VideoChannelTests: XCTestCase, @unchecked Sendable {
    private func expectFailure(_ reason: SSHFailure, openingFrom connection: SSHConnection) async {
        do {
            let channel = try await connection.openVideoChannel()
            channel.close()
            XCTFail("Video unexpectedly opened")
        } catch { XCTAssertEqual(error as? SSHFailure, reason) }
    }

    private func roundTrip(_ connection: SSHConnection) async throws {
        let payload = Data((0..<98317).map { UInt8(truncatingIfNeeded: $0) })
        try await connection.send(payload)
        let returned = try await connection.read(exactly: payload.count)
        XCTAssertEqual(returned, payload)
    }

    func testVideoIsolation() async throws {
        let service = try VideoLoopback()
        defer { service.shutdown() }
        let details = try service.next(VideoService.self)
        let endpoint = try SSHEndpoint(host: "127.0.0.1", port: details.ssh, account: "test")
        let verify: SSHConnection.VerifyHost = { key in
            guard key.fingerprint == details.fingerprint else { throw SSHFailure.keyChanged }
        }
        let desktop = SSHConnection()
        let shell = SSHConnection()
        let limit = Task {
            try await Task.sleep(for: .seconds(20))
            desktop.close()
            shell.close()
        }
        defer { limit.cancel(); desktop.close(); shell.close() }
        await expectFailure(.closed, openingFrom: desktop)
        try await desktop.connect(to: endpoint, method: .password(service.session),
                                  purpose: .desktop(port: details.port), verifyHost: verify)
        let video = try await desktop.openVideoChannel()
        let prefix = try await video.read(exactly: 2)
        XCTAssertEqual(prefix, Data([0, 255]))
        try await roundTrip(video)
        await expectFailure(.unsupported, openingFrom: video)
        await expectFailure(.unsupported, openingFrom: desktop)
        try await roundTrip(desktop)
        video.close()
        try await service.waitFor("closed", 1)
        try await roundTrip(desktop)

        try service.counts("deny")
        await expectFailure(.unsupported, openingFrom: desktop)
        try await roundTrip(desktop)
        try service.counts("refuse")
        await expectFailure(.unsupported, openingFrom: desktop)
        try await service.waitFor("closed", 2)
        try await roundTrip(desktop)

        try service.counts("stall")
        let pending = Task { try await desktop.openVideoChannel() }
        try await service.waitFor("execs", 3)
        pending.cancel()
        do { _ = try await pending.value; XCTFail("Cancelled open succeeded") }
        catch { XCTAssertEqual(error as? SSHFailure, .closed) }
        try await service.waitFor("closed", 3)
        try await roundTrip(desktop)
        await expectFailure(.timeout, openingFrom: desktop)
        try await service.waitFor("closed", 4)
        try await roundTrip(desktop)

        try service.counts("delay")
        let opening = Task { try await desktop.openVideoChannel() }
        try await service.waitFor("sessions", 6)
        opening.cancel()
        do { _ = try await opening.value; XCTFail("Cancelled channel opened") }
        catch { XCTAssertEqual(error as? SSHFailure, .closed) }
        try await roundTrip(desktop)
        try service.counts("resume")
        try await service.waitFor("closed", 5)
        XCTAssertEqual(try service.counts()["execs"], 4)

        try service.counts("echo")
        let reading = try await desktop.openVideoChannel()
        let readTask = Task { try await reading.read(exactly: 3) }
        readTask.cancel()
        do { _ = try await readTask.value; XCTFail("Cancelled read succeeded") }
        catch { XCTAssertEqual(error as? SSHFailure, .closed) }
        try await service.waitFor("closed", 6)
        try await roundTrip(desktop)
        let final = try await desktop.openVideoChannel()
        let bytes = try await final.read(exactly: 2)
        XCTAssertEqual(bytes, Data([0, 255]))
        let counts = try service.counts()
        XCTAssertEqual(counts["execs"], 6)
        XCTAssertEqual(counts["sessions"], 8)
        XCTAssertEqual(counts["forwards"], 1)
        XCTAssertEqual(counts["logins"], 1)
        XCTAssertEqual(counts["ptys"], 0)
        desktop.close()
        do { _ = try await final.read(upTo: 1); XCTFail("Video outlived its transport") }
        catch { XCTAssertEqual(error as? SSHFailure, .closed) }
        try service.counts("shell")
        try await shell.connect(to: endpoint, method: .password(service.session),
                                purpose: .shell(columns: 80, rows: 24), verifyHost: verify)
        await expectFailure(.unsupported, openingFrom: shell)
        try await roundTrip(shell)
    }
}
