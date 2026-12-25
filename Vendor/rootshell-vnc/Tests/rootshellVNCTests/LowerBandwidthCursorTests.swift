import CoreGraphics
import Foundation
import RFBProtocol
import RFBRendering
import XCTest

final class LowerBandwidthCursorTests: XCTestCase {
    private let rect = FramebufferRect(x: 1, y: 0, width: 4, height: 1, encoding: .cursor)
    private let rgb555 = Data([0x00, 0x7C, 0xE0, 0x03, 0x1F, 0x00, 0x10, 0x42, 0xF0])

    private func decoded(_ bytes: Data, format: PixelFormat) throws -> RemoteCursor {
        let update = try XCTUnwrap(RemoteCursorDecoder.decode(
            rect: rect, data: bytes, pixelFormat: format))
        guard case .shape(let shape) = update else {
            throw CursorError.hidden
        }
        return shape
    }

    private enum CursorError: Error { case hidden }

    private func checkPrimaryColors(_ bytes: Data, format: PixelFormat, gray: UInt8) throws {
        let cursor = try decoded(bytes, format: format)
        let pixels = try XCTUnwrap(cursor.image.dataProvider?.data) as Data
        XCTAssertEqual(pixels, Data([
            255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, gray, gray, gray, 255
        ]))
        XCTAssertEqual(cursor.hotspotX, 1)
        XCTAssertEqual(cursor.hotspotY, 0)
        XCTAssertEqual(cursor.shapePath.boundingBoxOfPath, CGRect(x: -1, y: 0, width: 4, height: 1))
    }

    func testRGB555ReadsTwoBytesPerPixel() throws {
        try checkPrimaryColors(rgb555, format: .rgb555, gray: 132)
    }

    func testBigEndianRGB565UsesTheChannelLimits() throws {
        let format = PixelFormat(bitsPerPixel: 16, depth: 16, bigEndian: true, trueColor: true,
                                 redMax: 31, greenMax: 63, blueMax: 31,
                                 redShift: 11, greenShift: 5, blueShift: 0)
        try checkPrimaryColors(Data([0xF8, 0, 7, 0xE0, 0, 31, 0xFF, 0xFF, 0xF0]),
                               format: format, gray: 255)
    }

    func testFullColorRemainsExactInBothByteOrders() throws {
        try checkPrimaryColors(Data([0, 0, 255, 0, 0, 255, 0, 0, 255, 0, 0, 0,
                                    111, 111, 111, 0, 0xF0]), format: .bgra8888, gray: 111)
        try checkPrimaryColors(Data([0, 255, 0, 0, 0, 0, 255, 0, 0, 0, 0, 255,
                                    0, 111, 111, 111, 0xF0]), format: .rgb888, gray: 111)
    }

    func testMaskedCursorReturnsAfterHiddenRecord() throws {
        let renderer = FramebufferRenderer(
            framebuffer: Framebuffer(width: 4, height: 1, pixelFormat: .rgb555),
            pixelFormat: .rgb555)
        func apply(_ bytes: Data) -> RemoteCursorUpdate? {
            renderer.applyBatch([(rect, bytes)], snapshot: false).cursorUpdate
        }
        let pixels = rgb555.prefix(8)
        guard case .hidden? = apply(pixels + Data([0])) else {
            return XCTFail("Expected a blank cursor mask to hide the shape")
        }
        guard case .shape(let cursor)? = apply(pixels + Data([0x60])) else {
            return XCTFail("The next non-empty 16-bit shape must replace the blank mask")
        }
        XCTAssertEqual(cursor.shapePath.boundingBoxOfPath, CGRect(x: 0, y: 0, width: 2, height: 1))
        let bytes = try XCTUnwrap(cursor.image.dataProvider?.data) as Data
        XCTAssertEqual([bytes[3], bytes[7], bytes[11], bytes[15]], [0, 255, 255, 0])
    }

    func testEachMaskRowStartsOnAByteBoundary() throws {
        let wide = FramebufferRect(x: 8, y: 1, width: 9, height: 2, encoding: .cursor)
        var bytes = Data(repeating: 0xFF, count: 9 * 2 * 2)
        // First row has the last pixel set, second row the first one. Seven
        // trailing bits per row are padding and must not leak into a pixel.
        bytes.append(contentsOf: [0x00, 0xFF, 0x80, 0x7F])
        let update = try XCTUnwrap(RemoteCursorDecoder.decode(
            rect: wide, data: bytes, pixelFormat: .rgb555))
        guard case .shape(let shape) = update else {
            return XCTFail("The masked shape should be visible")
        }
        let pixels = try XCTUnwrap(shape.image.dataProvider?.data) as Data
        for i in 0..<18 {
            let expected: UInt8 = (i == 8 || i == 9) ? 255 : 0
            XCTAssertEqual(pixels[i * 4 ..< (i + 1) * 4], Data(repeating: expected, count: 4))
        }
        XCTAssertTrue(shape.shapePath.contains(CGPoint(x: 0.5, y: -0.5)))
        XCTAssertTrue(shape.shapePath.contains(CGPoint(x: -7.5, y: 0.5)))
        XCTAssertFalse(shape.shapePath.contains(CGPoint(x: -6.5, y: 0.5)))
    }

    func testShortCursorPayloadDoesNotReplaceThePreviousShape() {
        for count in 0..<rgb555.count {
            XCTAssertNil(RemoteCursorDecoder.decode(
                rect: rect, data: rgb555.prefix(count), pixelFormat: .rgb555))
        }
    }
}
