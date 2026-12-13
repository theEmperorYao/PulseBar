import AppKit
import XCTest
@testable import PulseBar

final class CPUTabLayoutTests: XCTestCase {
    @MainActor func testTabBarStaysInPlaceAcrossShortAndLongPages() async throws {
        let store = MonitorStore()
        store.activeSection = .cpu
        let item = NSStatusBar.system.statusItem(withLength: 173)
        let panels = PanelCoordinator(store: store, statusItem: item)
        store.isPinned = true
        store.start()
        defer {
            store.stop()
            panels.hideAll()
            NSStatusBar.system.removeStatusItem(item)
        }
        panels.showDetail(.cpu, focus: false)
        for _ in 0..<50 where store.snapshot == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNotNil(store.snapshot)
        let window = try XCTUnwrap(NSApp.windows.first { $0.isVisible && $0.title == "PulseBar · 详情" })
        func picker(_ view: NSView) -> NSSegmentedControl? {
            if let control = view as? NSSegmentedControl, control.segmentCount == CPUTab.allCases.count { return control }
            for child in view.subviews {
                if let control = picker(child) { return control }
            }
            return nil
        }
        var initial: NSRect?
        for tab in CPUTab.allCases + [.overview, .processes] {
            store.cpuTab = tab
            try await Task.sleep(for: .milliseconds(220))
            let root = try XCTUnwrap(window.contentView)
            root.layoutSubtreeIfNeeded()
            let control = try XCTUnwrap(picker(root))
            let rect = control.convert(control.bounds, to: nil)
            print("CPU tab", tab.rawValue, rect)
            XCTAssertEqual(store.cpuTab, tab)
            XCTAssertEqual(control.selectedSegment, CPUTab.allCases.firstIndex(of: tab))
            if let initial {
                XCTAssertEqual(rect.minY, initial.minY, accuracy: 0.5)
                XCTAssertEqual(rect.minX, initial.minX, accuracy: 0.5)
                XCTAssertEqual(rect.width, initial.width, accuracy: 0.5)
            } else { initial = rect }
        }
    }
}
