import XCTest
import RFBProtocol
@testable import RFBTransport

final class MacCursorSubscriptionTests: XCTestCase {
    private func check(
        apple: Bool = true, localCursor: Bool = true, fullQuality: Bool = true,
        targetFPS: Int = 60, interval: Int32?
    ) async throws {
        let connection = ScriptedRFBConnection()
        var hello = (apple ? ProtocolVersion.apple : .v3_3).wireBytes()
        if apple {
            hello.append(contentsOf: [1, SecurityType.none.rawValue, 0, 0, 0, 0])
        } else {
            hello.append(contentsOf: [0, 0, 0, SecurityType.none.rawValue])
        }
        let size = Data([0, 2, 0, 1])
        hello.append(size)
        hello.append(PixelFormat.bgra8888.wireBytes())
        hello.append(contentsOf: [0, 0, 0, 3])
        hello.append(Data("RFB".utf8))
        await connection.enqueueServerBytes(hello)
        let session = TransportSession(
            host: "cursor.test", port: 5900, password: "",
            preferredEncodings: [.raw, .unknown(1105), .unknown(1104), .unknown(1100), .cursor],
            preferFullQualityVideo: fullQuality, targetFrameRate: targetFPS,
            serverRendersCursor: !localCursor, connection: connection)
        try await session.connect()
        let initial = await connection.sentBytes()
        let request = ClientMessage.framebufferUpdateRequest(
            incremental: false, x: 0, y: 0, width: 2, height: 1).serialize()
        XCTAssertEqual(initial.suffix(request.count), request)
        let acknowledged = Task {
            for await event in session.events {
                guard case .framebufferUpdate = event else { continue }
                try await session.finishFramebufferUpdate()
                return true
            }
            return false
        }
        var pixels = Data([0, 0, 0, 1, 0, 0, 0, 0])
        pixels.append(size)
        pixels.append(Data(repeating: 0, count: 4 + 2 * 4))
        await connection.enqueueServerBytes(pixels)
        for _ in 0..<200 {
            if await connection.sentBytes().count > initial.count { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let updated = await connection.sentBytes()
        await session.disconnect()
        let delivered = try await acknowledged.value
        XCTAssertTrue(delivered)
        let expected: ClientMessage
        if let interval {
            expected = .appleAutoFramebufferUpdate(
                intervalMilliseconds: interval, x: 0, y: 0, width: 2, height: 1)
        } else {
            expected = .framebufferUpdateRequest(
                incremental: true, x: 0, y: 0, width: 2, height: 1)
        }
        XCTAssertEqual(Data(updated.dropFirst(initial.count)), expected.serialize())
    }

    func testLosslessMacWithLocalCursorSubscribesAfterTheFirstFrame() async throws {
        try await check(interval: 16)
        try await check(targetFPS: 25, interval: 40)
    }

    func testLosslessServerCursorKeepsPolling() async throws {
        try await check(localCursor: false, interval: nil)
    }

    func testPortableServerKeepsPolling() async throws {
        try await check(apple: false, interval: nil)
    }

    func testExistingClassicSubscriptionRetainsItsInterval() async throws {
        try await check(fullQuality: false, interval: 0)
    }
}
