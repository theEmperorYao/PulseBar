import AppKit
import XCTest
@testable import PulseBar

final class IdleMemoryTests: XCTestCase {
    @MainActor func testQuickReopenCancelsUnloadAndIdleRebuilds() async throws {
        let store = MonitorStore()
        let item = NSStatusBar.system.statusItem(withLength: 120)
        let panels = PanelCoordinator(store: store, statusItem: item)
        defer {
            panels.hideAll()
            NSStatusBar.system.removeStatusItem(item)
        }
        let model = store.networkModel
        panels.showDetail(.memory, focus: false)
        let windows = NSApp.windows.filter { $0.isVisible && $0 is MonitorPanel }
        XCTAssertEqual(windows.count, 2)
        let roots = windows.map { $0.contentView }
        weak var memoryHost = windows.first { $0.title == "PulseBar · 详情" }?.contentView?.subviews.first
        XCTAssertNotNil(memoryHost)
        panels.hideAll()
        panels.scheduleUnload(after: 0.02)
        panels.showDetail(.cpu, focus: false)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNotNil(memoryHost)
        XCTAssertNil(memoryHost?.window)
        for (window, root) in zip(windows, roots) {
            XCTAssertTrue(window.contentView === root)
        }
        panels.hideAll()
        panels.scheduleUnload(after: 0.02)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(windows.allSatisfy { $0.contentView == nil })
        XCTAssertNil(memoryHost)
        panels.showDetail(.memory, focus: false)
        XCTAssertTrue(windows.allSatisfy { $0.isVisible && $0.contentView != nil })
        XCTAssertTrue(store.networkModel === model)
    }

    func testProcessListsOnlyWhenVisible() throws {
        let worker = SamplingWorker()
        XCTAssertNil(worker.sample().processes)
        worker.policy.settingsVisible = true
        let rows = try XCTUnwrap(worker.sample().processes)
        let own = try XCTUnwrap(rows.all.first { $0.identity.pid == getpid() })
        XCTAssertGreaterThan(own.footprint ?? 0, 0)
        worker.policy.settingsVisible = false
        XCTAssertNil(worker.sample().processes)
        worker.policy.panel = .overview
        XCTAssertNotNil(worker.sample().processes)
    }
}
