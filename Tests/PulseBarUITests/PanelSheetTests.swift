import XCTest
import AppKit
@testable import PulseBar

final class PanelSheetTests: XCTestCase {
    @MainActor func testSheetKeepsUnpinnedDetailOpenAndRestoresDismissal() async throws {
        let store = MonitorStore()
        let item = NSStatusBar.system.statusItem(withLength: 173)
        let panels = PanelCoordinator(store: store, statusItem: item)
        defer {
            panels.hideAll()
            NSStatusBar.system.removeStatusItem(item)
        }
        panels.showDetail(.system, focus: true)
        let detail = try XCTUnwrap(NSApp.windows.first { $0.isVisible && $0.title == "PulseBar · 详情" })
        let sheet = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 90),
                            styleMask: .titled, backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        defer { if detail.attachedSheet === sheet { detail.endSheet(sheet) } }
        panels.pointer(true, overview: false)
        panels.pointer(false, overview: false)
        detail.beginSheet(sheet, completionHandler: nil)
        try await Task.sleep(for: .milliseconds(480))
        XCTAssertTrue(detail.isVisible, "a queued pointer exit must not dismiss a sheet")
        XCTAssertTrue(detail.attachedSheet === sheet)
        panels.hideUnlessPinned()
        XCTAssertTrue(detail.isVisible, "a click in the sheet must not close its parent")
        XCTAssertFalse(store.isPinned)
        detail.endSheet(sheet, returnCode: .cancel)
        for _ in 0..<40 where detail.attachedSheet != nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertNil(detail.attachedSheet)
        XCTAssertTrue(detail.isVisible)
        panels.hideUnlessPinned()
        XCTAssertFalse(detail.isVisible, "ordinary outside clicks dismiss after the sheet closes")
    }
}
