import Foundation
import XCTest
import RFBProtocol
import RFBRendering
import zlib

final class ZlibFramebufferReuseTests: XCTestCase {
    private enum FixtureError: Error { case compressionFailed }

    // Produce a real continuous RFC 1950 stream. Each frame is supplied as a
    // nonzero-based slice so treating a Data index as a byte count would fail.
    private func frames(_ pixels: [Data], finish: Bool = false) throws -> [Data] {
        var stream = z_stream()
        guard deflateInit_(&stream, 1, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw FixtureError.compressionFailed }
        defer { deflateEnd(&stream) }
        return try pixels.map { bytes in
            let capacity = Int(compressBound(uLong(bytes.count))) + 128
            var compressed = Data(count: capacity)
            try bytes.withUnsafeBytes { raw in
                stream.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(bytes.count)
                try compressed.withUnsafeMutableBytes { target in
                    stream.next_out = target.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(capacity)
                    let status = deflate(&stream, finish ? Z_FINISH : Z_SYNC_FLUSH)
                    guard status == (finish ? Z_STREAM_END : Z_OK),
                          stream.avail_in == 0, stream.avail_out > 0
                    else { throw FixtureError.compressionFailed }
                }
            }
            let used = capacity - Int(stream.avail_out)
            var length = UInt32(used).bigEndian
            var packet = Data(count: 17)
            withUnsafeBytes(of: &length) { packet.append(contentsOf: $0) }
            packet.append(compressed.prefix(used))
            return packet.dropFirst(17)
        }
    }

    func testPersistentStreamSurvivesRepaintAndResize() throws {
        let screen = Framebuffer(width: 64, height: 64, pixelFormat: .bgra8888)
        let renderer = FramebufferRenderer(framebuffer: screen, pixelFormat: .bgra8888)
        let rect = FramebufferRect(x: 0, y: 0, width: 64, height: 64, encoding: .zlib)
        let initial = Data((0..<16384).map { UInt8(truncatingIfNeeded: $0 * 31 + $0 / 11) })
        var next = initial
        next[512] ^= 0xff
        let pictures = [initial, next, initial, next]
        let packets = try frames(pictures)
        for index in pictures.indices {
            if index == 2 { renderer.handleDesktopResize(width: 72, height: 80) }
            XCTAssertGreaterThan(packets[index].startIndex, 0)
            try renderer.applyRect(rect: rect, data: packets[index])
            XCTAssertEqual(screen.getPixels(x: 0, y: 0, width: 64, height: 64), pictures[index])
        }
    }

    func testShortAndExcessOutputNeverReplaceValidPixels() throws {
        let rect = FramebufferRect(x: 0, y: 0, width: 32, height: 8, encoding: .zlib)
        let pixels = Data(repeating: 0x28, count: 1024)
        let initial = try frames([pixels], finish: true)[0]
        for badSize in [1000, 1025, 2048] {
            let screen = Framebuffer(width: 32, height: 8, pixelFormat: .bgra8888)
            let renderer = FramebufferRenderer(framebuffer: screen, pixelFormat: .bgra8888)
            try renderer.applyRect(rect: rect, data: initial)
            let wrong = try frames([Data(repeating: 0x50, count: badSize)], finish: true)[0]
            XCTAssertThrowsError(try renderer.applyRect(rect: rect, data: wrong))
            XCTAssertEqual(screen.getPixels(x: 0, y: 0, width: 32, height: 8), pixels)
        }
    }

    func testSeparateStreamsAndSizeChangesAtSixteenBits() throws {
        let screen = Framebuffer(width: 40, height: 12, pixelFormat: .rgb555)
        let renderer = FramebufferRenderer(framebuffer: screen, pixelFormat: .rgb555)
        for width: UInt16 in [32, 32, 16, 32] {
            let rect = FramebufferRect(x: 2, y: 1, width: width, height: 8, encoding: .zlib)
            let pixels = Data(repeating: UInt8(width), count: Int(width) * 8 * 2)
            let wire = try frames([pixels], finish: true)[0]
            try renderer.applyRect(rect: rect, data: wire)
            XCTAssertEqual(screen.getPixels(x: 2, y: 1, width: Int(width), height: 8), pixels)
        }
    }

    func testInflateReusesSameSizeAndPreservesSharedValue() throws {
        let first = Data(repeating: 0x36, count: 16384)
        let second = Data(repeating: 0x7f, count: 16384)
        let packets = try frames([first, second, first])
        let decoder = try RFBZlibStreamInflater()
        var scratch = Data(count: first.count)
        let address = scratch.withUnsafeBytes { Int(bitPattern: $0.baseAddress) }
        try decoder.decompress(packets[0].dropFirst(4), maxOutputSize: first.count, into: &scratch)
        XCTAssertEqual(scratch, first)
        try decoder.decompress(packets[1].dropFirst(4), maxOutputSize: second.count, into: &scratch)
        XCTAssertEqual(address, scratch.withUnsafeBytes { Int(bitPattern: $0.baseAddress) })
        XCTAssertEqual(scratch, second)
        let retained = scratch
        try decoder.decompress(packets[2].dropFirst(4), maxOutputSize: first.count, into: &scratch)
        XCTAssertEqual(scratch, first)
        XCTAssertEqual(retained, second)
    }
}
