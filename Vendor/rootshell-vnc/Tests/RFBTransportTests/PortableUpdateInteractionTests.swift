import XCTest
import RFBProtocol
@testable import RFBTransport

final class PortableUpdateInteractionTests: XCTestCase {
    private let ms: UInt64 = 1_000_000

    @discardableResult
    private func show(_ stream: inout PortableUpdatePacer, _ start: UInt64,
                      cost: UInt64 = 1, bytes: Int = 4_000) -> PortableUpdatePacer.Action {
        stream.finishFrame(hasPixels: true, resized: false, bytes: bytes,
                           started: start * ms, finished: (start + cost) * ms)
    }

    private func moving(rate: Int = 60) -> PortableUpdatePacer {
        var stream = PortableUpdatePacer()
        stream.begin(frameRate: rate)
        for i: UInt64 in 0..<6 {
            let at = 10 + i * 72
            show(&stream, at)
            stream.sent(at: (at + 1) * ms, preRequest: stream.delivery == .paced)
        }
        return stream
    }

    func testRateUsesSelectedCeilingAndNoCatchUp() {
        for rate in [24, 30, 45, 60, 90, 120] {
            var stream = moving(rate: rate)
            let selected = min(60, rate)
            XCTAssertEqual(stream.requestRate, selected)
            XCTAssertEqual(stream.peakRequestRate, selected)
            XCTAssertEqual(stream.delayUntilRequest(at: 371 * ms), 1_000_000_000 / UInt64(selected))
            XCTAssertEqual(stream.delayUntilRequest(at: 430 * ms), 0)
            stream.sent(at: 430 * ms, preRequest: true)
            XCTAssertEqual(stream.delayUntilRequest(at: 431 * ms), 1_000_000_000 / UInt64(selected) - ms)
            XCTAssertNil(stream.delayUntilRequest(at: 850 * ms))
        }
    }

    func testBacksOffForSlowRepaintOrNoExtraFrames() {
        var stream = moving()
        XCTAssertEqual(stream.requestRate, 60)
        show(&stream, 393, cost: 18)
        XCTAssertEqual(stream.requestRate, 30)
        stream = moving()
        show(&stream, 402, bytes: 350_000)
        XCTAssertEqual(stream.requestRate, 30)
        stream = moving()
        for n: UInt64 in 1...18 { show(&stream, 370 + n * 34) }
        XCTAssertEqual(stream.requestRate, 30)
        show(&stream, 980, cost: 80)
        XCTAssertNil(stream.requestRate)
        XCTAssertEqual(stream.delivery, .requested)
        XCTAssertEqual(stream.peakRequestRate, 60)
        stream.begin(frameRate: 60)
        XCTAssertEqual(stream.peakRequestRate, 0)
    }

    func testWireTimeDoesNotConsumeDecoderBudget() {
        var stream = moving()
        XCTAssertEqual(stream.finishFrame(hasPixels: true, resized: false, bytes: 51_200,
            started: 500 * ms, received: 551 * ms, finished: 555 * ms), .paced)
        XCTAssertEqual(stream.requestRate, 30)
        XCTAssertEqual(stream.finishFrame(hasPixels: true, resized: false, bytes: 51_200,
            started: 605 * ms, received: 609 * ms, finished: 660 * ms), .poll)
        XCTAssertNil(stream.requestRate)
        stream = moving()
        XCTAssertEqual(stream.finishFrame(hasPixels: true, resized: false, bytes: 51_200,
            started: 500 * ms, received: 683 * ms, finished: 685 * ms), .poll)
        XCTAssertNil(stream.requestRate)
    }

    func testInputWhileDecoderHoldsCreditDoesNotDoublePollOrLoseTheNextInput() {
        var stream = PortableUpdatePacer()
        stream.begin(frameRate: 60)
        show(&stream, 1)
        stream.sent(at: 2 * ms, preRequest: false)
        stream.receivedPicture(started: 100 * ms, at: 105 * ms)
        XCTAssertEqual(stream.input(at: 110 * ms, motion: false), .request)
        XCTAssertEqual(stream.finishFrame(hasPixels: true, resized: false, bytes: 7000,
            started: 100 * ms, received: 105 * ms, finished: 115 * ms), .wait)
        XCTAssertEqual(stream.input(at: 170 * ms, motion: false), .none)
        stream.receivedPicture(started: 210 * ms, at: 215 * ms)
        XCTAssertEqual(stream.input(at: 220 * ms, motion: false), .request)
        XCTAssertEqual(stream.finishFrame(hasPixels: true, resized: false, bytes: 7000,
            started: 210 * ms, received: 215 * ms, finished: 225 * ms), .wait)
        XCTAssertEqual(stream.inputRequests, 2)
    }

    func testModeratelySlowLinkProbesAfterSeveralResponsesAndSustainsFastFrames() {
        var stream = PortableUpdatePacer()
        stream.begin(frameRate: 60)
        for i: UInt64 in 0..<8 {
            let at = 2 + 29 * i
            let result = show(&stream, at)
            XCTAssertEqual(result, i < 4 ? .poll : .paced)
            stream.sent(at: (at + 1) * ms, preRequest: i >= 4)
        }
        for n: UInt64 in 1...65 { show(&stream, 205 + n * 17) }
        XCTAssertEqual(stream.requestRate, 60)
        for n: UInt64 in 0..<12 {
            let now = (1311 + n * 17) * ms
            XCTAssertEqual(stream.delayUntilRequest(at: now), 0)
            stream.sent(at: now, preRequest: true)
        }
        XCTAssertNil(stream.delayUntilRequest(at: 1530 * ms))
    }

    func testInputCannotCreateAnIdleLoopOrOutrunTheFrameRate() {
        var stream = PortableUpdatePacer()
        XCTAssertEqual(stream.input(at: 2 * ms, motion: false), .none)
        stream.begin(frameRate: 60)
        XCTAssertEqual(stream.input(at: 10 * ms, motion: false), .none)
        show(&stream, 20)
        stream.sent(at: 21 * ms, preRequest: false)
        XCTAssertEqual(stream.input(at: 28 * ms, motion: false), .none)
        XCTAssertEqual(stream.input(at: 100 * ms, motion: true), .none)
        XCTAssertEqual(stream.input(at: 110 * ms, motion: false), .request)
        for n: UInt64 in 1...30 {
            XCTAssertEqual(stream.input(at: (110 + 35 * n) * ms, motion: false), .none)
        }
        XCTAssertEqual(stream.inputRequests, 1)
        XCTAssertNil(stream.delayUntilRequest(at: 1200 * ms))
        show(&stream, 1300)
        XCTAssertEqual(stream.input(at: 1400 * ms, motion: false), .request)
        XCTAssertEqual(stream.inputRequests, 2)
    }

    private func delayedPush() -> PortableUpdatePacer {
        var stream = PortableUpdatePacer()
        stream.begin(frameRate: 60)
        XCTAssertEqual(stream.endOfContinuousUpdates(), .wait)
        XCTAssertEqual(show(&stream, 10), .subscribe)
        XCTAssertEqual(stream.input(at: 100 * ms, motion: false), .none)
        XCTAssertEqual(show(&stream, 185), .wait)
        XCTAssertEqual(stream.input(at: 250 * ms, motion: false), .none)
        XCTAssertEqual(show(&stream, 330), .wait)
        XCTAssertEqual(stream.input(at: 400 * ms, motion: false), .pausePushAndRequest)
        XCTAssertEqual(stream.delivery, .requested)
        XCTAssertEqual(stream.pushPauses, 1)
        return stream
    }

    func testPauseWaitsForConfirmationThenResumesOnlyAfterMotion() {
        var stream = delayedPush()
        XCTAssertEqual(show(&stream, 480), .poll)
        XCTAssertEqual(stream.input(at: 500 * ms, motion: false), .request)
        XCTAssertEqual(show(&stream, 563), .poll)
        XCTAssertEqual(stream.endOfContinuousUpdates(), .wait)
        XCTAssertEqual(show(&stream, 600), .poll)
        XCTAssertEqual(show(&stream, 810), .poll)
        XCTAssertEqual(show(&stream, 870), .subscribe)
        XCTAssertEqual(stream.delivery, .continuous)
        XCTAssertEqual(stream.endOfContinuousUpdates(), .poll)
        XCTAssertEqual(stream.endOfContinuousUpdates(), .wait)
        XCTAssertEqual(show(&stream, 920), .poll)
        stream = delayedPush()
        XCTAssertEqual(stream.input(at: 420 * ms, motion: true), .none)
        XCTAssertEqual(show(&stream, 460), .poll)
        XCTAssertEqual(stream.endOfContinuousUpdates(), .wait)
        XCTAssertEqual(show(&stream, 490), .subscribe)
    }

    func testUnacknowledgedPauseDoesNotStallOrResubscribe() {
        var stream = delayedPush()
        for n: UInt64 in 1...20 {
            XCTAssertEqual(show(&stream, 400 + n * 100), .poll)
        }
        XCTAssertEqual(stream.delivery, .requested)
        XCTAssertEqual(stream.endOfContinuousUpdates(), .wait)
        XCTAssertEqual(stream.endOfContinuousUpdates(), .wait)
        XCTAssertEqual(show(&stream, 2490), .poll)
        XCTAssertEqual(stream.delivery, .requested)
        stream.begin(frameRate: 30)
        XCTAssertEqual(stream.pushPauses, 0)
        XCTAssertEqual(stream.inputRequests, 0)
    }

    func testFastIndependentMotionResumesPushEvenBetweenKeystrokes() {
        var stream = delayedPush()
        XCTAssertEqual(stream.endOfContinuousUpdates(), .wait)
        XCTAssertEqual(show(&stream, 465), .poll)
        XCTAssertEqual(stream.input(at: 475 * ms, motion: false), .request)
        XCTAssertEqual(show(&stream, 535), .poll)
        XCTAssertEqual(stream.finishFrame(hasPixels: false, resized: false, bytes: 20,
            started: 540 * ms, finished: 541 * ms), .poll)
        XCTAssertEqual(show(&stream, 600), .subscribe)
        XCTAssertEqual(stream.delivery, .continuous)
        XCTAssertEqual(stream.input(at: 620 * ms, motion: false), .none)
        XCTAssertEqual(stream.pushPauses, 1)
    }

    func testInterleavedOldFramesAndLongRTTAreNotMistakenForInputLatency() {
        var stream = PortableUpdatePacer()
        stream.begin(frameRate: 60)
        stream.observeGreeting(wait: 160 * ms)
        XCTAssertEqual(stream.endOfContinuousUpdates(), .wait)
        XCTAssertEqual(show(&stream, 10), .subscribe)
        for t: UInt64 in [200, 490, 780, 1070] {
            XCTAssertEqual(stream.input(at: t * ms, motion: false), .none)
            XCTAssertEqual(show(&stream, t - 10, cost: 19), .wait)
            XCTAssertEqual(show(&stream, t + 180), .wait)
        }
        XCTAssertEqual(stream.pushPauses, 0)
        XCTAssertEqual(stream.delivery, .continuous)
    }
}
