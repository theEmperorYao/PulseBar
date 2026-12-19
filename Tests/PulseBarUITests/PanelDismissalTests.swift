import AppKit
import XCTest
@testable import PulseBar

final class PanelDismissalTests: XCTestCase {
    @MainActor func testDelayedHoverExitChecksPointerAndEditing() async {
        func collapse(x: CGFloat, editing: Bool = false) -> Bool {
            PanelCoordinator.shouldCollapseDetail(
                mouse: CGPoint(x: x, y: 50),
                overview: CGRect(x: 0, y: 0, width: 100, height: 100),
                detail: CGRect(x: 110, y: 0, width: 200, height: 100),
                editing: editing)
        }
        XCTAssertFalse(collapse(x: 150, editing: true))
        XCTAssertFalse(collapse(x: 150))
        XCTAssertFalse(collapse(x: 50))
        XCTAssertFalse(collapse(x: 350, editing: true))
        XCTAssertTrue(collapse(x: 350))
    }
}
