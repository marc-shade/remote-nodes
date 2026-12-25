import XCTest
@testable import rootshellVNC

final class DisplayDemandTests: XCTestCase {
    private let s: UInt64 = 1_000_000_000

    @MainActor
    func testVisibilityEdgesIgnoreFocusChanges() async {
        var config = VNCConfiguration()
        config.monitorsDisplayProgress = true
        let session = VNCSession(configuration: config)
        XCTAssertEqual(session.lastStandardPictureTime, 0)
        var edges: [Bool] = []
        session.onDisplayVisibilityChanged = { edges.append($0) }
        session.setDisplayVisibility(false, focused: false)
        session.setDisplayVisibility(true, focused: false)
        session.setDisplayVisibility(true, focused: true)
        session.setDisplayVisibility(true, focused: false)
        XCTAssertTrue(session.isDisplayVisible)
        let sent = await session.requestMotionRefinement()
        XCTAssertFalse(sent)
        session.setDisplayVisibility(false, focused: false)
        session.setDisplayVisibility(false, focused: false)
        XCTAssertFalse(session.isDisplayVisible)
        XCTAssertEqual(edges, [false, true, false])
    }

    func testStaleReturnRequestsImmediatelyButDoesNotDuplicateProbe() {
        var recovery = DisplayRecovery()
        recovery.resumed(at: 9*s)
        XCTAssertTrue(recovery.requestOnReturn(at: 9*s, picture: 6*s, fallback: false))
        XCTAssertFalse(recovery.requestOnReturn(at: 9*s, picture: 6*s, fallback: false))
        XCTAssertEqual(recovery.tick(at: 10*s, picture: 6*s, received: 6*s, mayReconnect: true), .none)
        XCTAssertEqual(recovery.tick(at: 11*s, picture: 11*s, received: 11*s, mayReconnect: true), .recovered)
        recovery.resumed(at: 15*s)
        XCTAssertFalse(recovery.requestOnReturn(at: 15*s, picture: 11*s, fallback: false))
    }

    func testReturnKeepsFreshFramesAndInitialPictureChecks() {
        var recovery = DisplayRecovery()
        recovery.resumed(at: 9*s)
        XCTAssertFalse(recovery.requestOnReturn(at: 9*s, picture: 8*s, fallback: false))
        XCTAssertTrue(recovery.requestOnReturn(at: 9*s, picture: 8*s, fallback: true))
        var initial = DisplayRecovery()
        initial.becameVisible(at: 9*s, firstPicture: true)
        XCTAssertFalse(initial.requestOnReturn(at: 9*s, picture: 0, fallback: true))
        XCTAssertEqual(initial.tick(at: 10*s, picture: 0, received: 0, mayReconnect: true), .none)
        XCTAssertEqual(initial.tick(at: 16*s, picture: 0, received: 0, mayReconnect: true), .request)
    }
}
