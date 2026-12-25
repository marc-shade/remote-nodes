import Foundation
import VideoToolbox
import IOSurface
import os

protocol MotionPipe: Sendable {
    func read(exactly count: Int) async throws -> Data
    func send(_ bytes: Data) async throws
    func close() async
}

enum MotionError: Error {
    case mismatch, framing, format, hardware, decode, inactive
}

struct MotionDisplay: Equatable, Sendable {
    let port: UInt16
    let width: Int
    let height: Int

    func hello() throws -> Data {
        guard port != 0, (2...5120).contains(width), (2...2880).contains(height),
              width.isMultiple(of: 2), height.isMultiple(of: 2) else { throw MotionError.mismatch }
        var data = Data("RNV1".utf8)
        for n in [port, UInt16(width), UInt16(height)] {
            withUnsafeBytes(of: n.bigEndian) { data.append(contentsOf: $0) }
        }
        return data
    }
}

/// Retain the decoder's pixel buffer while Core Animation is using its surface.
final class MotionPicture: @unchecked Sendable {
    let buffer: CVPixelBuffer
    let surface: IOSurface
    init(_ image: CVPixelBuffer, display: MotionDisplay) throws {
        guard CVPixelBufferGetWidth(image) == display.width, CVPixelBufferGetHeight(image) == display.height,
              CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA,
              let io = CVPixelBufferGetIOSurface(image)?.takeUnretainedValue() else { throw MotionError.decode }
        buffer = image
        surface = io
    }
}

/// One decoder per SSH child. Frames are submitted serially, without reordering.
/// No intermediate RGB copies or queued undecoded access units on the UI thread.
final class MotionDecoder {
    static let maxFrame = 4 * 1024 * 1024
    private let display: MotionDisplay
    private var codec: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var sets: [Data] = []
    private var needsKey = true

    init(_ display: MotionDisplay) { self.display = display }
    deinit { if let codec { VTDecompressionSessionInvalidate(codec) } }

    private func configure(_ sps: Data, _ pps: Data) throws {
        if codec != nil && sets == [sps, pps] { return }
        var desc: CMVideoFormatDescription?
        let status = sps.withUnsafeBytes { (a: UnsafeRawBufferPointer) in
            pps.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault,
                    parameterSetCount: 2, parameterSetPointers: [
                        a.bindMemory(to: UInt8.self).baseAddress!, b.bindMemory(to: UInt8.self).baseAddress!],
                    parameterSetSizes: [a.count, b.count], nalUnitHeaderLength: 4, formatDescriptionOut: &desc)
            }
        }
        guard status == noErr, let desc else { throw MotionError.format }
        let size = CMVideoFormatDescriptionGetDimensions(desc)
        guard size.width == display.width, size.height == display.height else { throw MotionError.mismatch }
        if let codec { VTDecompressionSessionInvalidate(codec) }
        codec = nil
        let required = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary
        let output: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]
        ]
        guard VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: desc,
            decoderSpecification: required, imageBufferAttributes: output as CFDictionary,
            outputCallback: nil, decompressionSessionOut: &codec) == noErr, let codec else {
            throw MotionError.hardware
        }
        var hw: CFTypeRef?
        let checked = withUnsafeMutablePointer(to: &hw) { result in
            VTSessionCopyProperty(codec, key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
                                  allocator: nil, valueOut: result)
        }
        guard checked == noErr, (hw as? Bool) == true else { throw MotionError.hardware }
        format = desc
        sets = [sps, pps]
    }

    /// An idle notification is a reference boundary. Even with the same format,
    /// the encoder must send headers and a self-contained picture to resume.
    func idle() { needsKey = true }

    func decode(_ data: Data, sequence: UInt32) throws -> MotionPicture {
        guard (5...Self.maxFrame).contains(data.count) else { throw MotionError.framing }
        var sps: Data?, pps: Data?, idr = false
        var slices = [Range<Int>]()
        var bytes = 0
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let src = raw.bindMemory(to: UInt8.self)
            var next = 0
            func startCode() -> (Int, Int)? {
                while next + 2 < src.count {
                    if src[next] == 0 && src[next+1] == 0 && src[next+2] == 1 {
                        let start = next
                        next += 3
                        return (start, next)
                    }
                    next += 1
                }
                return nil
            }
            guard var marker = startCode(), marker.0 <= 1,
                  marker.0 == 0 || src[0] == 0 else { throw MotionError.framing }
            var count = 0
            while true {
                let following = startCode()
                var end = following?.0 ?? src.count
                let start = marker.1
                while end > start && src[end-1] == 0 { end -= 1 }
                count += 1
                guard count <= 512, end > start, src[start] & 0x80 == 0 else { throw MotionError.framing }
                let type = src[start] & 31
                switch type {
                case 7, 8:
                    guard end - start <= 65535, slices.isEmpty else { throw MotionError.format }
                    if type == 7 { sps = Data(src[start..<end]) } else { pps = Data(src[start..<end]) }
                case 1, 5:
                    guard slices.isEmpty || idr == (type == 5) else { throw MotionError.format }
                    idr = type == 5
                    slices.append(start..<end)
                    bytes += 4 + end - start
                case 6, 9, 12: break
                default: throw MotionError.format
                }
                guard let following else { break }
                marker = following
            }
        }
        guard !slices.isEmpty else { throw MotionError.format }
        if needsKey || sps != nil || pps != nil {
            guard idr, let sps, let pps else { throw MotionError.format }
            try configure(sps, pps)
        }
        guard let codec, let format else { throw MotionError.format }
        var memory: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
            blockLength: bytes, blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: bytes, flags: 0, blockBufferOut: &memory) == noErr, let block = memory,
            CMBlockBufferAssureBlockMemory(block) == noErr else { throw MotionError.decode }
        var pointer: UnsafeMutablePointer<CChar>?
        var capacity = 0
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: &capacity,
            totalLengthOut: nil, dataPointerOut: &pointer) == noErr, let pointer, capacity >= bytes else {
            throw MotionError.decode
        }
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var target = UnsafeMutableRawPointer(pointer)
            for range in slices {
                var length = UInt32(range.count).bigEndian
                memcpy(target, &length, 4)
                memcpy(target + 4, raw.baseAddress! + range.lowerBound, range.count)
                target += 4 + range.count
            }
        }
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: .invalid,
            presentationTimeStamp: CMTime(value: Int64(sequence), timescale: 60), decodeTimeStamp: .invalid)
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
            sampleSizeArray: &bytes, sampleBufferOut: &sample) == noErr, let sample else { throw MotionError.decode }
        let result = OSAllocatedUnfairLock<CVPixelBuffer?>(uncheckedState: nil)
        let status = VTDecompressionSessionDecodeFrame(codec, sampleBuffer: sample, flags: [],
                                                       infoFlagsOut: nil) { status, info, image, _, _ in
            if status == noErr, !info.contains(.frameDropped) { result.withLockUnchecked { $0 = image } }
        }
        guard status == noErr, let image = result.withLockUnchecked({ $0 }) else { throw MotionError.decode }
        let picture = try MotionPicture(image, display: display)
        needsKey = false
        return picture
    }
}

enum MotionReader {
    /// ACK only images the viewer actually accepted. No dropping compressed P frames.
    static func receive(_ pipe: any MotionPipe, display: MotionDisplay,
                        present: @escaping @MainActor @Sendable (MotionPicture?, Int) throws -> Void) async throws {
        let request = try display.hello()
        try await pipe.send(request)
        guard try await pipe.read(exactly: request.count) == request else { throw MotionError.mismatch }
        let decoder = MotionDecoder(display)
        var last: UInt32 = 0
        while !Task.isCancelled {
            let header = try await pipe.read(exactly: 8)
            guard header.count == 8 else { throw MotionError.framing }
            let length = Int(header.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
            let seq = header.suffix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            if length == 0 && seq == 0 && last > 0 {
                decoder.idle()
                try await present(nil, 0)
            } else {
                guard length > 0, length <= MotionDecoder.maxFrame, last != .max,
                      seq == last + 1 else { throw MotionError.framing }
                let data = try await pipe.read(exactly: length)
                try Task.checkCancellation()
                guard data.count == length else { throw MotionError.framing }
                let picture = try decoder.decode(data, sequence: seq)
                try await present(picture, length)
                last = seq
            }
            try await pipe.send(Data(header.suffix(4)))
        }
        try Task.checkCancellation()
    }
}
