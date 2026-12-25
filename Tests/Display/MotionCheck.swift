// Build with Sources/MotionDecoder.swift. Only connect stdin/stdout to a
// disposable test desktop. No screenshots, real login data or image files.
import Foundation
import CoreVideo

private enum Check: Error { case endOfStream, truncated, incomplete, wrongFormat, noVariation, arguments }

private final class Channel: MotionPipe, @unchecked Sendable {
    let input = FileHandle.standardInput
    let output = FileHandle.standardOutput
    private var waitingForHeader = false
    func read(exactly count: Int) async throws -> Data {
        var bytes = Data()
        while bytes.count < count {
            guard let more = try input.read(upToCount: count - bytes.count), !more.isEmpty else {
                if waitingForHeader && bytes.isEmpty { throw Check.endOfStream }
                throw Check.truncated
            }
            bytes.append(more)
        }
        waitingForHeader = count == 10 && bytes == Data("RNV1".utf8) + bytes.suffix(6)
        return bytes
    }
    func send(_ bytes: Data) async throws {
        try output.write(contentsOf: bytes)
        waitingForHeader = bytes.count == 4
    }
    func close() async {}
}

@main @MainActor struct MotionCheck {
    static func main() async {
        let args = CommandLine.arguments
        do {
            guard args.count == 4, let port = UInt16(args[1]), let width = Int(args[2]),
                  let height = Int(args[3]) else { throw Check.arguments }
            let display = MotionDisplay(port: port, width: width, height: height)
            var count = 0, idle = 0, received = 0
            var first: UInt64?
            var changed = 0
            let channel = Channel()
            do {
                try await MotionReader.receive(channel, display: display) { picture, length in
                    guard let picture else { idle += 1; return }
                    let buffer = picture.buffer
                    guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
                        throw Check.wrongFormat
                    }
                    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
                    guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw Check.wrongFormat }
                    var sum: UInt64 = 0
                    for y in stride(from: 0, to: height, by: 16) {
                        let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer))
                        for x in stride(from: 0, to: width, by: 16) {
                            sum = sum &* 31 &+ UInt64(row.load(fromByteOffset: 4*x, as: UInt32.self))
                        }
                    }
                    if let first {
                        if first != sum { changed += 1 }
                    } else { first = sum }
                    count += 1
                    received += length
                }
                throw Check.incomplete
            } catch Check.endOfStream {
                guard count >= 2 else { throw Check.incomplete }
                guard changed > 0 else { throw Check.noVariation }
                FileHandle.standardError.write(Data("hardware frames=\(count) changed=\(changed) idle=\(idle) bytes=\(received)\n".utf8))
            }
        } catch {
            FileHandle.standardError.write(Data("Motion check stopped: \(error)\n".utf8))
            exit(1)
        }
    }
}
