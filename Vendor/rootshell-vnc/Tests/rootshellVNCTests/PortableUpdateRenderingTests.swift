import Foundation
import XCTest
@testable import RFBProtocol
@testable import RFBRendering
@testable import rootshellVNC

final class PortableUpdateRenderingTests: XCTestCase {
    func testPublishPhaseLimitsCorrectionAndResetsAfterIdle() {
        let interval: UInt64 = 16_666_666
        let first: UInt64 = 1_000_000_000
        let anchor = StandardFramebufferPipeline.publishAnchor
        XCTAssertEqual(anchor(0, first, interval, true), first)
        let late = first + interval + 1_200_000
        XCTAssertEqual(anchor(first, late, interval, true), first + interval)
        XCTAssertEqual(anchor(first, late, interval, false), late)
        let later = first + 31_000_000
        XCTAssertEqual(anchor(first, later, interval, true), later - 4_000_000)
        XCTAssertEqual(anchor(first, first + 900_000_000, interval, true), first + 900_000_000)
        XCTAssertEqual(anchor(first, first - 1, interval, true), first - 1)
        XCTAssertEqual(anchor(first, first + 1, interval, true), first + 1)
        var previous = first
        for frame: UInt64 in 1...120 {
            let next = first + interval * frame
            previous = anchor(previous, next + frame % 4 * 1_000_000, interval, true)
            XCTAssertEqual(previous, next)
        }
    }

    func testScrollingAndSidewaysCopiesMatchAnImmutableSource() {
        for format in [PixelFormat.rgb555, PixelFormat.bgra8888] {
            let screen = Framebuffer(width: 17, height: 9, pixelFormat: format)
            let bytes = screen.bytesPerPixel
            let input = Data((0..<(17 * 9 * bytes)).map { UInt8(truncatingIfNeeded: $0) })
            func copy(_ x: Int, _ y: Int, _ dx: Int, _ dy: Int, _ w: Int, _ h: Int,
                      file: StaticString = #filePath, line: UInt = #line) {
                screen.update(x: 0, y: 0, width: 17, height: 9, data: input)
                screen.copyRect(srcX: x, srcY: y, dstX: dx, dstY: dy, width: w, height: h)
                var expected = input
                for row in 0..<9 {
                    for col in 0..<17 where row >= dy && col >= dx {
                        guard min(x, y, dx, dy) >= 0,
                              row - dy < h, col - dx < w,
                              row - dy + y < 9, col - dx + x < 17 else { continue }
                        for i in 0..<bytes {
                            expected[(row * 17 + col) * bytes + i] =
                                input[((row - dy + y) * 17 + col - dx + x) * bytes + i]
                        }
                    }
                }
                XCTAssertEqual(screen.getPixels(x: 0, y: 0, width: 17, height: 9),
                               expected, file: file, line: line)
            }
            copy(0, 0, 0, 1, 17, 8)
            copy(0, 1, 0, 0, 17, 8)
            copy(0, 0, 0, 4, 100, 100)
            copy(0, 3, 0, 0, 17, 50)
            copy(0, 0, 2, 0, 13, 9)
            copy(2, 1, 0, 0, 15, 8)
            copy(0, 0, 2, 1, 17, 9)
            copy(3, 5, 3, 5, 7, 3)
            copy(-1, 0, 0, 0, 8, 3)
            copy(0, 0, 1, -1, 8, 3)
            copy(0, 0, 0, 1, 0, 4)
        }
    }
}
