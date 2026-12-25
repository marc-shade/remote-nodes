import XCTest
@testable import rootshellVNC

final class DisplayRecoveryTests: XCTestCase {
    private let s: UInt64 = 1_000_000_000

    func testStaticDesktopDoesNotTriggerRecovery() {
        var check = DisplayRecovery()
        XCTAssertEqual(check.tick(at: 900*s, picture: 1, received: 1, mayReconnect: true), .none)
        check.becameVisible(at: 901*s)
        XCTAssertEqual(check.tick(at: 902*s, picture: 902*s, received: 902*s, mayReconnect: true), .none)
        XCTAssertEqual(check.tick(at: 1800*s, picture: 902*s, received: 902*s, mayReconnect: true), .none)
    }

    func testFocusAndInputCannotPostponeAStallForever() {
        var check = DisplayRecovery()
        check.becameVisible(at: 100*s)
        for n: UInt64 in 101...115 {
            check.input(at: n*s)
            check.becameVisible(at: n*s)
            let action = check.tick(at: n*s, picture: 2*s, received: 3*s, mayReconnect: true)
            switch n {
            case 101: XCTAssertEqual(action, .request)
            case 108: XCTAssertEqual(action, .retry)
            case 115: XCTAssertEqual(action, .reconnect)
            default: XCTAssertEqual(action, .none)
            }
        }
        XCTAssertEqual(check.tick(at: 500*s, picture: 2*s, received: 3*s, mayReconnect: true), .none)
    }

    func testDelayedPictureCompletesRecoveryAndSuppressesNewRequests() {
        var check = DisplayRecovery()
        check.input(at: 100*s)
        XCTAssertEqual(check.tick(at: 103*s, picture: 1, received: 2, mayReconnect: true), .none)
        XCTAssertEqual(check.tick(at: 104*s, picture: 1, received: 2, mayReconnect: true), .request)
        XCTAssertEqual(check.tick(at: 112*s, picture: 1, received: 2, mayReconnect: true), .retry)
        XCTAssertEqual(check.tick(at: 113*s, picture: 113*s, received: 113*s, mayReconnect: true), .recovered)
        XCTAssertEqual(check.tick(at: 200*s, picture: 113*s, received: 113*s, mayReconnect: true), .none)
    }

    func testLiveTrafficCanNeverAuthorizeAutomaticDisconnect() {
        var check = DisplayRecovery()
        XCTAssertEqual(check.manual(at: 10*s), .request)
        XCTAssertEqual(check.manual(at: 11*s), .none)
        XCTAssertEqual(check.tick(at: 17*s, picture: 1, received: 16*s, mayReconnect: true), .none)
        XCTAssertEqual(check.tick(at: 24*s, picture: 1, received: 24*s, mayReconnect: true), .none)
        XCTAssertEqual(check.tick(at: 31*s, picture: 1, received: 31*s, mayReconnect: true), .offerReconnect)
        XCTAssertEqual(check.tick(at: 32*s, picture: 32*s, received: 32*s, mayReconnect: true), .recovered)
    }

    func testAnUnfocusedViewerOrAControlReplyBlocksAutomaticDisconnect() {
        for reply: UInt64 in [0, 105*s] {
            var check = DisplayRecovery()
            let focused = reply > 0
            check.becameVisible(at: 99*s, firstPicture: true)
            XCTAssertEqual(check.tick(at: 104*s, picture: 0, received: 0, mayReconnect: focused), .none)
            XCTAssertEqual(check.tick(at: 106*s, picture: 0, received: reply, mayReconnect: focused), .request)
            let bytes = focused ? 107*s : 0
            XCTAssertEqual(check.tick(at: 113*s, picture: 0, received: bytes, mayReconnect: focused), .retry)
            XCTAssertEqual(check.tick(at: 120*s, picture: 0, received: bytes, mayReconnect: focused), .offerReconnect)
        }
    }

    private func inactiveStall() -> DisplayRecovery {
        var check = DisplayRecovery()
        check.becameVisible(at: 100*s)
        XCTAssertEqual(check.tick(at: 101*s, picture: 1, received: 1, mayReconnect: false), .request)
        XCTAssertEqual(check.tick(at: 108*s, picture: 1, received: 1, mayReconnect: false), .retry)
        XCTAssertEqual(check.tick(at: 115*s, picture: 1, received: 1, mayReconnect: false), .offerReconnect)
        return check
    }

    func testRefocusRechecksStalledViewerBeforeDisconnecting() {
        var check = inactiveStall()
        check.resumed(at: 115*s)
        for n: UInt64 in 116...134 {
            check.resumed(at: n*s)
            check.input(at: n*s)
            let action = check.tick(at: n*s, picture: 1, received: 1, mayReconnect: true)
            switch n {
            case 120: XCTAssertEqual(action, .request)
            case 127: XCTAssertEqual(action, .retry)
            case 134: XCTAssertEqual(action, .reconnect)
            default: XCTAssertEqual(action, .none)
            }
        }
    }

    func testMissingPictureAndInputAloneCannotRearmAStall() {
        var check = inactiveStall()
        for n: UInt64 in 116...180 {
            check.becameVisible(at: n*s)
            check.input(at: n*s)
            XCTAssertEqual(check.tick(at: n*s, picture: 0, received: 1, mayReconnect: true), .none)
        }
        check.resumed(at: 200*s)
        XCTAssertEqual(check.tick(at: 200*s, picture: 0, received: 1, mayReconnect: true), .none)
        XCTAssertEqual(check.tick(at: 201*s, picture: 0, received: 1, mayReconnect: true), .request)
    }

    func testLatePictureAfterRefocusClearsWarningWithoutNewProbe() {
        var check = inactiveStall()
        check.resumed(at: 130*s)
        XCTAssertEqual(check.tick(at: 131*s, picture: 129*s, received: 129*s, mayReconnect: true), .recovered)
        XCTAssertEqual(check.tick(at: 400*s, picture: 129*s, received: 129*s, mayReconnect: true), .none)
    }

    func testFreshReplyOrFocusLossStillProtectsRefocusedSession() {
        for reply: UInt64 in [0, 132*s] {
            var check = inactiveStall()
            check.resumed(at: 130*s)
            XCTAssertEqual(check.tick(at: 131*s, picture: 1, received: 1, mayReconnect: true), .request)
            XCTAssertEqual(check.tick(at: 138*s, picture: 1, received: reply, mayReconnect: true), .retry)
            XCTAssertEqual(check.tick(at: 145*s, picture: 1, received: reply, mayReconnect: reply > 0), .offerReconnect)
            XCTAssertEqual(check.tick(at: 300*s, picture: 1, received: reply, mayReconnect: true), .none)
        }
    }
}
