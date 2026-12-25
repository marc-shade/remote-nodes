import XCTest
import RFBProtocol
@testable import RFBTransport

final class LosslessSubscriptionTests: XCTestCase {
    func testAppleWaitsForTheBaseBeforeSwitchingToChanges() async throws {
        let wire = ScriptedRFBConnection()
        var greeting = ProtocolVersion.apple.wireBytes()
        greeting.append(contentsOf: [1, SecurityType.none.rawValue, 0, 0, 0, 0, 0, 2, 0, 1])
        greeting.append(PixelFormat.bgra8888.wireBytes())
        greeting.append(contentsOf: [0, 0, 0, 3, 82, 70, 66])
        await wire.enqueueServerBytes(greeting)
        let transport = TransportSession(host: "screen.test", port: 5900, password: "",
            preferredEncodings: [.raw, .unknown(1105), .unknown(1104), .unknown(1100), .cursor],
            preferFullQualityVideo: true, targetFrameRate: 60, serverRendersCursor: false, connection: wire)
        try await transport.connect()
        let consumer = Task {
            var count = 0
            for await event in transport.events {
                guard case .framebufferUpdate = event else { continue }
                count += 1
                try await transport.finishFramebufferUpdate(awaitingLosslessBase: count < 3)
                if count == 3 { break }
            }
            return count
        }
        let full = ClientMessage.framebufferUpdateRequest(
            incremental: false, x: 0, y: 0, width: 2, height: 1).serialize()
        let next = ClientMessage.framebufferUpdateRequest(
            incremental: true, x: 0, y: 0, width: 2, height: 1).serialize()
        let push = ClientMessage.appleAutoFramebufferUpdate(
            intervalMilliseconds: 16, x: 0, y: 0, width: 2, height: 1).serialize()
        let initial = await wire.sentBytes()
        XCTAssertEqual(initial.suffix(full.count), full)
        for (x, expected): (UInt8, Data) in [(0, full), (0, next), (1, push)] {
            let before = await wire.sentBytes()
            await wire.enqueueServerBytes(Data([
                0, 0, 0, 1, 0, x, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0, 7, 31, 45, 0]))
            for _ in 0..<200 {
                if await wire.sentBytes().count > before.count { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            let after = await wire.sentBytes()
            XCTAssertEqual(Data(after.dropFirst(before.count)), expected)
        }
        await transport.disconnect()
        let count = try await consumer.value
        XCTAssertEqual(count, 3)
    }
}
