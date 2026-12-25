import XCTest
@testable import RFBTransport

final class PortableUpdatePacerTests: XCTestCase {
    private let ms: UInt64 = 1_000_000

    private func picture(_ state: inout PortableUpdatePacer, at time: UInt64,
                         cost: UInt64 = 2, bytes: Int = 32_000) -> PortableUpdatePacer.Action {
        state.finishFrame(hasPixels: true, resized: false, bytes: bytes,
                          started: time * ms, finished: (time + cost) * ms)
    }

    private func moving() -> PortableUpdatePacer {
        var state = PortableUpdatePacer()
        state.begin(frameRate: 60)
        XCTAssertEqual(picture(&state, at: 20), .poll)
        state.sent(at: 22 * ms, preRequest: false)
        XCTAssertEqual(picture(&state, at: 174), .poll)
        state.sent(at: 176 * ms, preRequest: false)
        XCTAssertEqual(picture(&state, at: 330), .paced)
        return state
    }

    func testMotionHasOneBoundedRequestScheduleAndExpiresOnIdle() {
        var state = moving()
        for i in 0..<8 {
            let now = UInt64(332 + 34 * i) * ms
            XCTAssertEqual(state.delayUntilRequest(at: now), 0)
            state.sent(at: now, preRequest: true)
            if i < 7 {
                XCTAssertEqual(state.delayUntilRequest(at: now + 5 * ms), 28_333_333)
            }
        }
        XCTAssertNil(state.delayUntilRequest(at: 610 * ms))
        XCTAssertEqual(state.preRequests, 8)
        var slow = moving()
        XCTAssertNil(slow.delayUntilRequest(at: 635 * ms))
        XCTAssertEqual(picture(&slow, at: 5000), .poll)
        XCTAssertEqual(slow.delivery, .requested)
    }

    func testFastScreensIsolatedEditsAndSlowDecodersStayOnDemand() {
        var state = PortableUpdatePacer()
        state.begin(frameRate: 60)
        for time in [10, 44, 77, 108, 3000, 8000, 15000] as [UInt64] {
            XCTAssertEqual(picture(&state, at: time), .poll)
            state.sent(at: (time + 2) * ms, preRequest: false)
            XCTAssertNil(state.delayUntilRequest(at: time * ms))
        }
        state = moving()
        XCTAssertEqual(picture(&state, at: 480, cost: 74), .poll)
        state = moving()
        XCTAssertEqual(picture(&state, at: 480, bytes: 1_048_576), .poll)
        XCTAssertEqual(state.delivery, .requested)
    }

    func testLongGreetingExpandsOnlyTheActiveMotionBudget() {
        var state = PortableUpdatePacer()
        state.begin(frameRate: 60)
        state.observeGreeting(wait: 500 * ms)
        XCTAssertNil(state.delayUntilRequest(at: 500 * ms))
        XCTAssertEqual(picture(&state, at: 600), .poll)
        state.sent(at: 602 * ms, preRequest: false)
        XCTAssertEqual(picture(&state, at: 1110), .poll)
        state.sent(at: 1112 * ms, preRequest: false)
        XCTAssertEqual(picture(&state, at: 1620), .paced)
        XCTAssertEqual(state.delayUntilRequest(at: 2120 * ms), 0)
        XCTAssertNil(state.delayUntilRequest(at: 2220 * ms))
        XCTAssertEqual(picture(&state, at: 3000), .poll)
    }

    func testMetadataDoesNotExtendBurstAndOnlyRetriesFirstPictureOnce() {
        var state = PortableUpdatePacer()
        state.begin(frameRate: 60)
        func metadata(_ now: UInt64) -> PortableUpdatePacer.Action {
            state.finishFrame(hasPixels: false, resized: false, bytes: 26,
                              started: now * ms, finished: now * ms)
        }
        XCTAssertEqual(metadata(1), .full)
        XCTAssertEqual(metadata(2), .poll)
        state = moving()
        for n in 1...10 { _ = metadata(UInt64(330 + n * 30)) }
        XCTAssertNil(state.delayUntilRequest(at: 640 * ms))
    }

    func testConfirmedPushCancelsPollingAndNeverStartsAnEnableLoop() {
        var state = PortableUpdatePacer()
        state.begin(frameRate: 60)
        XCTAssertEqual(state.endOfContinuousUpdates(), .wait)
        XCTAssertEqual(picture(&state, at: 1), .subscribe)
        XCTAssertEqual(picture(&state, at: 35), .wait)
        XCTAssertEqual(state.endOfContinuousUpdates(), .poll)
        XCTAssertEqual(state.endOfContinuousUpdates(), .wait)
        XCTAssertEqual(picture(&state, at: 70), .poll)
        state = moving()
        XCTAssertEqual(state.endOfContinuousUpdates(), .subscribe)
        XCTAssertNil(state.delayUntilRequest(at: 332 * ms))
        XCTAssertEqual(state.finishFrame(hasPixels: false, resized: true, bytes: 0,
                                         started: 350 * ms, finished: 352 * ms), .full)
        XCTAssertEqual(state.delivery, .continuous)
        XCTAssertEqual(picture(&state, at: 500), .wait)
        state.begin(frameRate: 60)
        XCTAssertEqual(state.delivery, .requested)
        XCTAssertEqual(state.preRequests, 0)
        XCTAssertEqual(picture(&state, at: 100), .poll)
    }
}
