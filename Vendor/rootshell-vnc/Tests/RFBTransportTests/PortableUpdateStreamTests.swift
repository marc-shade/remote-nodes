import XCTest
import RFBProtocol
@testable import RFBTransport

/// Drive the production reader and writer. Test synchronization uses wire
/// replies and consumer credit so the checks do not depend on an idle host.
final class PortableUpdateStreamTests: XCTestCase {
    private struct Peer {
        let connection: ScriptedRFBConnection
        let session: TransportSession
        let greeting: Data

        func traffic() async -> Data {
            let bytes = await connection.sentBytes()
            return Data(bytes.dropFirst(greeting.count))
        }

        func expect(_ expected: Data, file: StaticString = #filePath, line: UInt = #line) async throws {
            for _ in 0..<300 {
                if await traffic().count >= expected.count { break }
                try await Task.sleep(for: .milliseconds(4))
            }
            let result = await traffic()
            XCTAssertEqual(result, expected, file: file, line: line)
        }

        func waitForUpdate(_ count: UInt64, file: StaticString = #filePath, line: UInt = #line) async throws {
            for _ in 0..<300 {
                if await session.statisticsSnapshot().framebufferUpdateCount == count { return }
                try await Task.sleep(for: .milliseconds(4))
            }
            XCTFail("Expected \(count) framebuffer updates", file: file, line: line)
        }
    }

    private let subscription = Data([150, 1, 0, 0, 0, 0, 0, 2, 0, 1])
    private let incremental = Data([3, 1, 0, 0, 0, 0, 0, 2, 0, 1])
    private let full = Data([3, 0, 0, 0, 0, 0, 0, 2, 0, 1])
    private let pixels = Data([0,0,0,1, 0,0,0,0, 0,2,0,1, 0,0,0,0, 8,9,10,0, 11,12,13,0])
    private let empty = Data([0,0,0,0])
    private let request = Data([248,0,0,0, 0x80,0,0,0x0f, 3,9,8,7])
    private let reply = Data([248,0,0,0, 0,0,0,3, 3,9,8,7])
    private let hints = Data([0xff,0xff,0xfe,0xc8, 0xff,0xff,0xfe,0xc7])

    private func makePeer(apple: Bool = false, adaptive: Bool = true) async throws -> Peer {
        let conn = ScriptedRFBConnection()
        var script = (apple ? ProtocolVersion.apple : ProtocolVersion.v3_8).wireBytes()
        script.append(contentsOf: [1, SecurityType.none.rawValue, 0,0,0,0, 0,2,0,1])
        script.append(PixelFormat.bgra8888.wireBytes())
        script.append(contentsOf: [0,0,0,3, 86,78,67])
        await conn.enqueueServerBytes(script)
        let session = TransportSession(host: "rfb.test", port: 5900, password: "",
                                       preferredEncodings: [.raw],
                                       adaptiveFramebufferUpdates: adaptive,
                                       connection: conn)
        try await session.connect()
        let greeting = await conn.sentBytes()
        XCTAssertEqual(Data(greeting.suffix(10)), full)
        XCTAssertEqual(greeting.range(of: hints) != nil, adaptive && !apple)
        return Peer(connection: conn, session: session, greeting: greeting)
    }

    func testContinuousRequiresServerOfferAndCompletedPixels() async throws {
        let peer = try await makePeer()
        await peer.connection.enqueueServerBytes(Data([150]) + pixels + request)
        try await peer.waitForUpdate(1)
        let beforeCredit = await peer.traffic()
        XCTAssertTrue(beforeCredit.isEmpty)
        try await peer.session.finishFramebufferUpdate()
        try await peer.expect(subscription + reply)
        await peer.connection.enqueueServerBytes(pixels + request)
        try await peer.waitForUpdate(2)
        try await peer.session.finishFramebufferUpdate()
        try await peer.expect(subscription + reply + reply)
        try await peer.session.requestFramebufferUpdate(incremental: true)
        try await peer.session.requestFramebufferUpdate(incremental: false)
        try await peer.expect(subscription + reply + reply + full)
        let mode = await peer.session.statisticsSnapshot().framebufferDelivery
        XCTAssertEqual(mode, .continuous)
        await peer.session.disconnect()
    }

    func testLateOfferResizeAndServerStop() async throws {
        let peer = try await makePeer()
        await peer.connection.enqueueServerBytes(pixels)
        try await peer.waitForUpdate(1)
        try await peer.session.finishFramebufferUpdate()
        try await peer.expect(incremental)
        await peer.connection.enqueueServerBytes(Data([150]))
        try await peer.expect(incremental + subscription)
        let resize = Data([0,0,0,1, 0,0,0,0, 0,5,0,3, 255,255,255,33])
        await peer.connection.enqueueServerBytes(resize)
        try await peer.waitForUpdate(2)
        try await peer.session.finishFramebufferUpdate()
        let changes = Data([150,1,0,0,0,0,0,5,0,3, 3,0,0,0,0,0,0,5,0,3])
        let expected = incremental + subscription + changes
        try await peer.expect(expected)
        await peer.connection.enqueueServerBytes(Data([150,150]) + request)
        try await peer.expect(expected + Data([3,1,0,0,0,0,0,5,0,3]) + reply)
        await peer.session.disconnect()
    }

    func testPlainServerMetadataThenPictureStillUsesTypeThree() async throws {
        let peer = try await makePeer()
        await peer.connection.enqueueServerBytes(empty + empty + pixels)
        var expected = Data()
        for i in 1...3 {
            try await peer.waitForUpdate(UInt64(i))
            try await peer.session.finishFramebufferUpdate()
            expected.append(i == 1 ? full : incremental)
            try await peer.expect(expected)
        }
        let stats = await peer.session.statisticsSnapshot()
        XCTAssertEqual(stats.framebufferDelivery, .requested)
        XCTAssertEqual(stats.preRequestedUpdates, 0)
        await peer.session.disconnect()
    }

    func testFenceLengthFlagsAndNoReplyToReplies() async throws {
        let peer = try await makePeer()
        let payload = Data(0..<64)
        let maximum = Data([248,0,0,0, 0x80,0,0,1, 64]) + payload
        let response = Data([248,0,0,0, 0,0,0,1, 64]) + payload
        let zero = Data([248,0,0,0, 0x80,0,0,0, 0])
        let zeroReply = Data([248,0,0,0, 0,0,0,0, 0])
        await peer.connection.enqueueServerBytes(reply + maximum + zero + request)
        try await peer.expect(response + zeroReply + reply)
        await peer.session.disconnect()
    }

    func testOversizeFenceStopsWithoutConsumingAnotherMessage() async throws {
        let peer = try await makePeer()
        await peer.connection.enqueueServerBytes(Data([248,0,0,0, 0x80,0,0,1, 65]) + pixels)
        await peer.connection.finishServerStream()
        var rejected = false
        for await event in peer.session.events {
            if case .error(.protocolViolation(let reason)) = event {
                rejected = reason.contains("Fence")
                break
            }
        }
        XCTAssertTrue(rejected)
        let bytes = await peer.traffic()
        XCTAssertTrue(bytes.isEmpty)
        await peer.session.disconnect()
    }

    func testClassicOptOutAndAppleStayOutOfNegotiation() async throws {
        for apple in [false, true] {
            let peer = try await makePeer(apple: apple, adaptive: apple)
            await peer.connection.enqueueServerBytes(pixels)
            try await peer.waitForUpdate(1)
            try await peer.session.finishFramebufferUpdate()
            try await peer.expect(incremental)
            await peer.session.disconnect()
        }
    }

    func testFailedSecurityResultNeverRequestsPixelsOrPublishesServerInit() async throws {
        let conn = ScriptedRFBConnection()
        var script = ProtocolVersion.v3_8.wireBytes()
        script.append(contentsOf: [1, SecurityType.vncAuthentication.rawValue])
        script.append(Data(repeating: 0x30, count: 16))
        script.append(contentsOf: [0,0,0,1, 0,0,0,6])
        script.append(Data("denied".utf8))
        await conn.enqueueServerBytes(script)
        await conn.finishServerStream()
        let session = TransportSession(host: "rfb.test", port: 5900, password: UUID().uuidString,
                                       preferredEncodings: [.raw], adaptiveFramebufferUpdates: true,
                                       connection: conn)
        do {
            try await session.connect()
            XCTFail("Rejected login connected")
        } catch let error as VNCProtocolError {
            XCTAssertEqual(error, .authenticationFailed("denied"))
        }
        var expected = Data([1])
        expected.append(ClientMessage.setPixelFormat(.bgra8888).serialize())
        expected.append(ClientMessage.setEncodings([
            .raw, .zrle, .zlib, .copyRect, .cursor, .xCursor, .desktopSize, .extendedDesktopSize,
            .extendedClipboard, .fence, .continuousUpdates
        ]).serialize())
        let bytes = await conn.sentBytes()
        // Skip protocol version, selected type and the fixed-size VNC response.
        XCTAssertEqual(Data(bytes.dropFirst(12 + 1 + 16)), expected)
        let stats = await session.statisticsSnapshot()
        XCTAssertEqual(stats.framebufferUpdateCount, 0)
        await session.disconnect()
        for await event in session.events {
            if case .serverInit = event { XCTFail("Published ServerInit for a rejected login") }
        }
    }

    func testPacingStopsOnIdleAndResumesAfterCoalescedUpdates() async throws {
        let peer = try await makePeer()
        for index in 1...3 {
            await peer.connection.enqueueServerBytes(pixels)
            try await peer.waitForUpdate(UInt64(index))
            try await peer.session.finishFramebufferUpdate()
            if index < 3 { try await Task.sleep(for: .milliseconds(90)) }
        }
        try await Task.sleep(for: .milliseconds(420))
        let first = await peer.traffic()
        XCTAssertGreaterThan(first.count, 30)
        XCTAssertLessThanOrEqual(first.count, 100)
        XCTAssertEqual(first.count % 10, 0)
        for offset in stride(from: 0, to: first.count, by: 10) {
            XCTAssertEqual(first.subdata(in: offset..<(offset + 10)), incremental)
        }
        let idle = await peer.session.statisticsSnapshot()
        XCTAssertEqual(idle.framebufferDelivery, .requested)
        XCTAssertGreaterThan(idle.preRequestedUpdates, 0)
        try await Task.sleep(for: .milliseconds(120))
        let later = await peer.traffic()
        XCTAssertEqual(later, first)
        await peer.connection.enqueueServerBytes(pixels)
        try await peer.waitForUpdate(4)
        try await peer.session.finishFramebufferUpdate()
        try await peer.expect(first + incremental)
        await peer.session.disconnect()
    }

    func testDirectSinkBackpressureSerializesCopyRectAndFence() async throws {
        let peer = try await makePeer()
        await peer.session.setFramebufferUpdateSink { _ in true }
        let copy = Data([0,0,0,1, 0,1,0,0, 0,1,0,1, 0,0,0,1, 0,0,0,0])
        await peer.connection.enqueueServerBytes(Data([150]) + pixels + copy + request)
        try await peer.waitForUpdate(1)
        try await peer.session.finishDirectFramebufferUpdate()
        try await peer.waitForUpdate(2)
        let blocked = await peer.traffic()
        XCTAssertEqual(blocked, subscription)
        let usage = await peer.session.statisticsSnapshot().encodingUsage
        XCTAssertEqual(usage.first(where: { $0.encoding == .copyRect })?.rectangles, 1)
        try await peer.session.finishDirectFramebufferUpdate()
        try await peer.expect(subscription + reply)
        await peer.session.disconnect()
    }
}
