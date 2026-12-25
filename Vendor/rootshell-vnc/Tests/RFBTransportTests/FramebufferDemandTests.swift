import XCTest
import RFBProtocol
@testable import RFBTransport

final class FramebufferDemandTests: XCTestCase {
    private let update = Data([0,0,0,1, 0,0,0,0, 0,2,0,1, 0,0,0,0, 8,9,10,0, 11,12,13,0])
    private let enable = Data([150,1,0,0,0,0,0,2,0,1])
    private let disable = Data([150,0,0,0,0,0,0,2,0,1])
    private let incremental = Data([3,1,0,0,0,0,0,2,0,1])
    private let full = Data([3,0,0,0,0,0,0,2,0,1])

    func testLateStopDoesNotCancelRestoredPush() {
        var state = PortableUpdatePacer()
        state.begin(frameRate: 60)
        XCTAssertEqual(state.endOfContinuousUpdates(), .wait)
        XCTAssertEqual(state.finishFrame(hasPixels: true, resized: false, bytes: 8,
                                         started: 1, finished: 2), .subscribe)
        XCTAssertTrue(state.setDemand(.hidden))
        XCTAssertFalse(state.setDemand(.auxiliary))
        XCTAssertEqual(state.input(at: 3, motion: false), .none)
        XCTAssertFalse(state.setDemand(.visible))
        XCTAssertEqual(state.resumeAction(full: true), .full)
        XCTAssertEqual(state.finishFrame(hasPixels: true, resized: false, bytes: 8,
                                         started: 4, finished: 5), .poll)
        XCTAssertEqual(state.endOfContinuousUpdates(), .subscribe)
        XCTAssertEqual(state.delivery, .continuous)
    }

    func testReducedModeDefersLatePushOfferAndPreservesResize() {
        var state = PortableUpdatePacer()
        state.begin(frameRate: 60)
        XCTAssertFalse(state.setDemand(.hidden))
        XCTAssertEqual(state.endOfContinuousUpdates(), .wait)
        XCTAssertEqual(state.finishFrame(hasPixels: true, resized: false, bytes: 8,
                                         started: 1, finished: 2), .poll)
        XCTAssertEqual(state.finishFrame(hasPixels: false, resized: true, bytes: 0,
                                         started: 3, finished: 4), .full)
        XCTAssertEqual(state.finishFrame(hasPixels: true, resized: false, bytes: 8,
                                         started: 5, finished: 6), .poll)
        XCTAssertFalse(state.setDemand(.visible))
        XCTAssertEqual(state.resumeAction(full: false), .subscribe)
        XCTAssertEqual(FramebufferDemand.hidden.pollDelay, .seconds(1))
        XCTAssertEqual(FramebufferDemand.auxiliary.pollDelay, .milliseconds(250))
        XCTAssertNil(FramebufferDemand.visible.pollDelay)
        XCTAssertEqual(FramebufferDemand.hidden.losslessInterval(0), 0)
    }

    private func connect(apple: Bool = false, adaptive: Bool = true, dct: Bool = false) async throws
        -> (TransportSession, ScriptedRFBConnection, Data) {
        let conn = ScriptedRFBConnection()
        var script = (apple ? ProtocolVersion.apple : ProtocolVersion.v3_8).wireBytes()
        script.append(contentsOf: [1, SecurityType.none.rawValue, 0,0,0,0, 0,2,0,1])
        script.append(PixelFormat.bgra8888.wireBytes())
        script.append(contentsOf: [0,0,0,3, 86,78,67])
        await conn.enqueueServerBytes(script)
        var encodings: [Encoding] = apple ? [.unknown(1105), .unknown(1104), .raw] : [.raw]
        if dct { encodings.insert(.appleMultiVariantScreenshare, at: 0) }
        let session = TransportSession(
            host: "demand.test", port: 5900, password: "",
            preferredEncodings: encodings,
            adaptiveFramebufferUpdates: adaptive, preferFullQualityVideo: apple && !dct,
            targetFrameRate: 60, connection: conn)
        try await session.connect()
        return (session, conn, await conn.sentBytes())
    }

    private func expect(_ expected: Data, _ conn: ScriptedRFBConnection,
                        file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if await conn.sentBytes().count >= expected.count { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let result = await conn.sentBytes()
        XCTAssertEqual(result, expected, file: file, line: line)
    }

    private func finish(_ session: TransportSession, count: UInt64) async throws {
        for _ in 0..<400 {
            if await session.statisticsSnapshot().framebufferUpdateCount == count {
                try await session.finishFramebufferUpdate()
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("No framebuffer update arrived")
    }

    func testAuxiliaryPausesPushButKeepsConsumingFramesAndControl() async throws {
        let (session, conn, greeting) = try await connect()
        await conn.enqueueServerBytes(Data([150]) + update)
        try await finish(session, count: 1)
        try await expect(greeting + enable, conn)
        try await session.setDisplayDemand(.auxiliary, revision: 2, refresh: false)
        let before = greeting + enable + disable
        try await expect(before, conn)
        let fence = Data([248,0,0,0, 0x80,0,0,1, 0])
        let ack = Data([248,0,0,0, 0,0,0,1, 0])
        await conn.enqueueServerBytes(Data([150]) + update + fence)
        try await finish(session, count: 2)
        try await expect(before + ack, conn)
        try await expect(before + ack + incremental, conn)
        try await session.setDisplayDemand(.visible, revision: 3, refresh: true)
        try await session.setDisplayDemand(.hidden, revision: 1, refresh: false)
        try await expect(before + ack + incremental + enable + full, conn)
        await session.disconnect()
    }

    func testAppleLosslessSlowsAndRestoresItsNegotiatedSubscription() async throws {
        let (session, conn, greeting) = try await connect(apple: true, adaptive: false)
        await conn.enqueueServerBytes(update)
        try await finish(session, count: 1)
        let normal = ClientMessage.appleAutoFramebufferUpdate(
            intervalMilliseconds: 16, x: 0, y: 0, width: 2, height: 1).serialize()
        let slow = ClientMessage.appleAutoFramebufferUpdate(
            intervalMilliseconds: 1000, x: 0, y: 0, width: 2, height: 1).serialize()
        try await expect(greeting + normal, conn)
        try await session.setDisplayDemand(.hidden, revision: 1, refresh: false)
        try await expect(greeting + normal + slow, conn)
        try await session.setDisplayDemand(.visible, revision: 2, refresh: true)
        try await expect(greeting + normal + slow + normal + full, conn)
        let refine = try await session.requestMotionRefinement()
        XCTAssertFalse(refine)
        await session.disconnect()
    }

    func testRefinementRequiresIdleVisibleDCTAndNeverChangesItsInterval() async throws {
        let (session, conn, greeting) = try await connect(apple: true, adaptive: false, dct: true)
        let before = try await session.requestMotionRefinement()
        XCTAssertFalse(before)
        let base = Data([0,0,0,1, 0,0,0,0, 0,2,0,1, 0,0,3,243, 0,0,0,1,0])
        await conn.enqueueServerBytes(base)
        try await finish(session, count: 1)
        let subscription = ClientMessage.appleAutoFramebufferUpdate(
            intervalMilliseconds: 0, x: 0, y: 0, width: 2, height: 1).serialize()
        try await expect(greeting + subscription, conn)
        try await session.setDisplayDemand(.hidden, revision: 1, refresh: false)
        let hidden = try await session.requestMotionRefinement()
        XCTAssertFalse(hidden)
        try await session.setDisplayDemand(.visible, revision: 2, refresh: false)
        let visible = try await session.requestMotionRefinement()
        XCTAssertTrue(visible)
        try await expect(greeting + subscription + subscription + full, conn)
        await session.disconnect()
    }

    func testHiddenPollingWaitsForClockWhileControlRepliesRemainLive() async throws {
        let (session, conn, greeting) = try await connect()
        await conn.enqueueServerBytes(update)
        try await finish(session, count: 1)
        try await expect(greeting + incremental, conn)
        try await session.setDisplayDemand(.hidden, revision: 1, refresh: false)
        let fence = Data([248,0,0,0, 0x80,0,0,1, 0])
        let ack = Data([248,0,0,0, 0,0,0,1, 0])
        await conn.enqueueServerBytes(update + fence)
        try await finish(session, count: 2)
        try await expect(greeting + incremental + ack, conn)
        try await expect(greeting + incremental + ack + incremental, conn)
        try await session.setDisplayDemand(.visible, revision: 2, refresh: true)
        try await expect(greeting + incremental + ack + incremental + full, conn)
        await session.disconnect()
    }

    func testPortableOptOutIgnoresBackgroundPacing() async throws {
        let (session, conn, greeting) = try await connect(adaptive: false)
        try await session.setDisplayDemand(.hidden, revision: 1, refresh: false)
        await conn.enqueueServerBytes(update)
        try await finish(session, count: 1)
        try await expect(greeting + incremental, conn)
        try await session.setDisplayDemand(.visible, revision: 2, refresh: false)
        try await expect(greeting + incremental, conn)
        await session.disconnect()
    }
}
