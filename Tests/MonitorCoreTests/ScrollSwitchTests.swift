import XCTest
@testable import MonitorCore

final class ScrollSwitchTests: XCTestCase {
    func testMouseWheelNavigationHasShortCooldown() {
        var policy = ScrollSwitchPolicy()
        XCTAssertEqual(policy.consume(delta: 1, precise: false, at: 1), 1)
        XCTAssertNil(policy.consume(delta: 1, precise: false, at: 1.1))
        XCTAssertEqual(policy.consume(delta: -1, precise: false, at: 1.3), -1)
    }
    func testOneTrackpadGestureCannotSkipSeveralSections() {
        var policy = ScrollSwitchPolicy()
        XCTAssertNil(policy.consume(delta: 8, precise: true, began: true, at: 1))
        XCTAssertEqual(policy.consume(delta: 18, precise: true, at: 1.02), 1)
        XCTAssertNil(policy.consume(delta: 100, precise: true, at: 1.2))
        XCTAssertNil(policy.consume(delta: 0, precise: true, ended: true, at: 1.3))
        XCTAssertEqual(policy.consume(delta: -28, precise: true, began: true, at: 1.5), -1)
    }
    func testInertiaAndTinyAccidentalMotionDoNotNavigate() {
        var policy = ScrollSwitchPolicy()
        XCTAssertNil(policy.consume(delta: 300, precise: true, momentum: true, at: 1))
        XCTAssertNil(policy.consume(delta: 8, precise: true, at: 1.1))
        XCTAssertNil(policy.consume(delta: -8, precise: true, at: 1.2))
        XCTAssertNil(policy.consume(delta: -10, precise: true, at: 1.3))
    }
    func testInvalidInputAndPausedGestureReset() {
        var policy = ScrollSwitchPolicy()
        XCTAssertNil(policy.consume(delta: .nan, precise: true, at: 1))
        XCTAssertNil(policy.consume(delta: 20, precise: true, at: 1))
        XCTAssertNil(policy.consume(delta: 10, precise: true, at: 2))
        XCTAssertEqual(policy.consume(delta: 15, precise: true, at: 2.1), 1)
    }
}
