import XCTest
import RFBProtocol
@testable import rootshellVNC

final class LosslessBaseTests: XCTestCase {
    private typealias Band = (FramebufferRect, Data)
    private func band(_ x: UInt16, _ y: UInt16, _ w: UInt16, _ h: UInt16,
                      _ encoding: RFBProtocol.Encoding = .raw, _ payload: Data = Data()) -> Band {
        (FramebufferRect(x: x, y: y, width: w, height: h, encoding: encoding), payload)
    }

    func testMacWaitsForUnionAcrossOverlapsAndOutOfOrderBands() {
        var tracker = StandardInitialFramePresentationTracker()
        func apply(_ rects: [Band]) -> Bool {
            tracker.ingest(rects, framebufferWidth: 1920, framebufferHeight: 1080, requireLosslessBase: true)
        }
        XCTAssertFalse(apply([band(0, 0, 0, 0, .cursor)]))
        XCTAssertFalse(apply([band(0, 700, 1920, 380, .tight)]))
        for _ in 0..<120 {
            XCTAssertFalse(apply([band(100, 730, 1000, 300, .zrle)]))
        }
        XCTAssertFalse(apply([band(0, 0, 1920, 699, .zlib)]))
        XCTAssertTrue(tracker.suppressesPresentation)
        XCTAssertEqual(tracker.uncoveredRegions, [CGRect(x: 0, y: 699, width: 1920, height: 1)])
        XCTAssertTrue(apply([band(0, 698, 1920, 3)]))
        XCTAssertFalse(tracker.suppressesPresentation)
        XCTAssertTrue(apply([band(1, 1, 1, 1)]))
        tracker.reset()
        XCTAssertFalse(apply([band(0, 0, 1, 1)]))
    }

    func testNewSizeAndFailedDecodeRequireNewBase() {
        var tracker = StandardInitialFramePresentationTracker()
        func apply(_ bands: [Band], width: Int, ok: Bool = true) -> Bool {
            tracker.ingest(bands, framebufferWidth: width, framebufferHeight: 2,
                           requireLosslessBase: true, decoded: ok)
        }
        XCTAssertTrue(apply([band(0, 0, 2, 2)], width: 2))
        XCTAssertFalse(apply([band(0, 0, 2, 2), band(0, 0, 4, 2, .desktopSize),
                              band(2, 0, 2, 2)], width: 4))
        XCTAssertFalse(apply([band(0, 0, 2, 2)], width: 4, ok: false))
        XCTAssertFalse(apply([band(0, 0, 2, 2)], width: 4))
        XCTAssertTrue(apply([band(2, 0, 2, 2)], width: 4))
    }

    func testCopyRectCanOnlyCopyKnownPixels() {
        var tracker = StandardInitialFramePresentationTracker()
        func apply(_ rect: Band) -> Bool {
            tracker.ingest([rect], framebufferWidth: 6, framebufferHeight: 2, requireLosslessBase: true)
        }
        XCTAssertFalse(apply(band(0, 0, 2, 2)))
        XCTAssertFalse(apply(band(0, 0, 2, 2, .copyRect, Data([0, 2, 0, 0]))))
        XCTAssertFalse(apply(band(2, 0, 4, 2)))
        XCTAssertTrue(apply(band(0, 0, 2, 2, .copyRect, Data([0, 2, 0, 0]))))
    }

    func testCombinedMacDisplaysRequireBothScreensButNotTheGap() {
        var tracker = StandardInitialFramePresentationTracker()
        let displays = [CGRect(x: -100, y: 0, width: 100, height: 100),
                        CGRect(x: 0, y: 10, width: 100, height: 80)]
        func apply(_ rect: Band) -> Bool {
            tracker.ingest([rect], framebufferWidth: 200, framebufferHeight: 100,
                displayRegions: displays, requireLosslessBase: true)
        }
        XCTAssertFalse(apply(band(0, 0, 100, 100)))
        XCTAssertFalse(apply(band(100, 10, 100, 79)))
        XCTAssertTrue(apply(band(100, 89, 100, 1)))
    }
}
