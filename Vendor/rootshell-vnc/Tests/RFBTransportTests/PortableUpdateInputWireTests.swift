import XCTest
import RFBProtocol
@testable import RFBTransport

/// Exercise the production serializer and read loop against a deterministic
/// protocol transcript, including both directions of the continuous extension.
final class PortableUpdateInputWireTests: XCTestCase {
    private let frame = Data([0,0,0,1, 0,0,0,0, 0,2,0,1, 0,0,0,0, 1,2,3,0, 4,5,6,0])
    private let incremental = Data([3,1,0,0,0,0,0,2,0,1])
    private let push = Data([150,1,0,0,0,0,0,2,0,1])
    private let stopPush = Data([150,0,0,0,0,0,0,2,0,1])
    private let key = Data([4,1,0,0,0,0,0,97,4,0,0,0,0,0,0,97])
    private let batch: [ClientInputEvent] = [.key(downFlag: true, key: 97), .key(downFlag: false, key: 97)]

    private func connect(adaptive: Bool, apple: Bool = false) async throws
        -> (ScriptedRFBConnection, TransportSession, Int) {
        let socket = ScriptedRFBConnection()
        var bytes = (apple ? ProtocolVersion.apple : ProtocolVersion.v3_8).wireBytes()
        bytes.append(contentsOf: [1, SecurityType.none.rawValue, 0,0,0,0, 0,2,0,1])
        bytes.append(PixelFormat.bgra8888.wireBytes())
        bytes.append(contentsOf: [0,0,0,3,86,78,67])
        await socket.enqueueServerBytes(bytes)
        let session = TransportSession(host: "rfb.test", port: 5900, password: "",
                                       preferredEncodings: [.raw],
                                       adaptiveFramebufferUpdates: adaptive, connection: socket)
        try await session.connect()
        return (socket, session, await socket.sentBytes().count)
    }

    private func receive(_ bytes: Data, _ count: UInt64, _ socket: ScriptedRFBConnection,
                         _ session: TransportSession) async throws {
        await socket.enqueueServerBytes(bytes)
        for _ in 0..<250 {
            if await session.statisticsSnapshot().framebufferUpdateCount == count {
                try await session.finishFramebufferUpdate()
                return
            }
            try await Task.sleep(for: .milliseconds(3))
        }
        XCTFail("Timed out on framebuffer credit")
    }

    private func check(_ socket: ScriptedRFBConnection, _ start: Int, _ expected: Data,
                       file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<250 {
            if await socket.sentBytes().count >= start + expected.count { break }
            try await Task.sleep(for: .milliseconds(3))
        }
        let actual = await socket.sentBytes()
        XCTAssertEqual(Data(actual.dropFirst(start)), expected, file: file, line: line)
    }

    func testOrderedInputAndOneRefreshPerPictureEvenOnRepeat() async throws {
        let (socket, session, start) = try await connect(adaptive: true)
        try await receive(frame, 1, socket, session)
        try await check(socket, start, incremental)
        try await Task.sleep(for: .milliseconds(55))
        try await session.sendInputEvents(batch)
        try await session.sendKeyEvent(downFlag: true, key: 97)
        try await session.sendKeyEvent(downFlag: false, key: 97)
        try await check(socket, start, incremental + key + incremental + key)
        let stats = await session.statisticsSnapshot()
        XCTAssertEqual(stats.inputRequests, 1)
        XCTAssertEqual(stats.preRequestedUpdates, 0)
        await session.disconnect()
    }

    func testHoverWheelAndDragCannotMasqueradeAsRepeatedPresses() async throws {
        let (socket, session, start) = try await connect(adaptive: true)
        try await receive(frame, 1, socket, session)
        try await check(socket, start, incremental)
        try await Task.sleep(for: .milliseconds(55))
        try await session.sendPointerEvent(buttonMask: 0, x: 1, y: 0)
        try await session.sendInputEvents([.pointer(buttonMask: 8, x: 1, y: 0),
                                          .pointer(buttonMask: 0, x: 1, y: 0)])
        let unchanged = await session.statisticsSnapshot()
        XCTAssertEqual(unchanged.inputRequests, 0)
        try await session.sendPointerEvent(buttonMask: 1, x: 1, y: 0)
        let clicked = await session.statisticsSnapshot()
        XCTAssertEqual(clicked.inputRequests, 1)
        let bytes = await socket.sentBytes()
        XCTAssertEqual(Data(bytes.suffix(16)), Data([5,1,0,1,0,0]) + incremental)
        let copy = Data([0,0,0,1, 0,1,0,0, 0,1,0,1, 0,0,0,1, 0,0,0,0])
        try await receive(copy, 2, socket, session)
        try await Task.sleep(for: .milliseconds(65))
        try await session.sendPointerEvent(buttonMask: 1, x: 0, y: 0)
        try await session.sendPointerEvent(buttonMask: 0, x: 0, y: 0)
        let end = await session.statisticsSnapshot()
        XCTAssertEqual(end.inputRequests, 1)
        XCTAssertEqual(end.copyRectPixels, 1)
        await session.disconnect()
    }

    func testLatePicturesPausePushAfterKeysAndConfirmationPrecedesRestart() async throws {
        let (socket, session, start) = try await connect(adaptive: true)
        try await receive(Data([150]) + frame, 1, socket, session)
        try await check(socket, start, push)
        var expected = push
        for count: UInt64 in 2...3 {
            try await session.sendInputEvents(batch)
            expected.append(key)
            try await Task.sleep(for: .milliseconds(110))
            try await receive(frame, count, socket, session)
            try await check(socket, start, expected)
        }
        try await session.sendInputEvents(batch)
        expected.append(key + stopPush + incremental)
        try await check(socket, start, expected)
        let paused = await session.statisticsSnapshot()
        XCTAssertEqual(paused.continuousPauses, 1)
        XCTAssertEqual(paused.framebufferDelivery, .requested)
        try await receive(Data([150]) + frame, 4, socket, session)
        expected.append(incremental)
        try await check(socket, start, expected)
        try await session.sendInputEvents([.pointer(buttonMask: 8, x: 1, y: 0),
                                          .pointer(buttonMask: 0, x: 1, y: 0)])
        expected.append(contentsOf: [5,8,0,1,0,0,5,0,0,1,0,0])
        try await receive(frame, 5, socket, session)
        try await check(socket, start, expected + push)
        let resumed = await session.statisticsSnapshot()
        XCTAssertEqual(resumed.framebufferDelivery, .continuous)
        await session.disconnect()
    }

    func testClassicAndAppleNeverAppendRefreshToInput() async throws {
        for apple in [false, true] {
            let (socket, session, start) = try await connect(adaptive: apple, apple: apple)
            try await receive(frame, 1, socket, session)
            try await check(socket, start, incremental)
            try await Task.sleep(for: .milliseconds(60))
            try await session.sendInputEvents(batch)
            try await check(socket, start, incremental + key)
            let stats = await session.statisticsSnapshot()
            XCTAssertNil(stats.requestRate)
            XCTAssertEqual(stats.inputRequests, 0)
            await session.disconnect()
        }
    }

    func testOneReadAheadDuringSplitCopyWaitsForDecodeBeforeRearming() async throws {
        let (socket, session, start) = try await connect(adaptive: true)
        var requests = Data()
        for i: UInt64 in 1...3 {
            try await receive(frame, i, socket, session)
            requests.append(incremental)
            try await check(socket, start, requests)
            if i < 3 { try await Task.sleep(for: .milliseconds(75)) }
        }
        let header = Data([0,0,0,1, 0,1,0,0, 0,1,0,1, 0,0,0,1])
        await socket.enqueueServerBytes(header)
        let expected = incremental + incremental + incremental + incremental
        try await check(socket, start, expected)
        try await Task.sleep(for: .milliseconds(55))
        try await check(socket, start, expected)
        await socket.enqueueServerBytes(Data([0,0,0,0]))
        for _ in 0..<250 {
            if await session.statisticsSnapshot().framebufferUpdateCount == 4 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        let pending = await session.statisticsSnapshot()
        XCTAssertEqual(pending.framebufferUpdateCount, 4)
        XCTAssertEqual(pending.copyRectPixels, 1)
        try await Task.sleep(for: .milliseconds(55))
        try await check(socket, start, expected)
        try await session.finishFramebufferUpdate()
        try await check(socket, start, expected + incremental)
        await session.disconnect()
    }
}
