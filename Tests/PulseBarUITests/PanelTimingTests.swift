import XCTest
import AppKit
@testable import PulseBar

final class PanelTimingTests: XCTestCase {
    @MainActor func testContentFollowsPanelSize() throws {
        let store = MonitorStore()
        let item = NSStatusBar.system.statusItem(withLength: 173)
        let panels = PanelCoordinator(store: store, statusItem: item)
        defer {
            panels.hideAll()
            NSStatusBar.system.removeStatusItem(item)
        }
        panels.showDetail(.cpu, focus: false)
        let windows = NSApp.windows.compactMap { $0 as? MonitorPanel }.filter(\.isVisible)
        XCTAssertEqual(windows.count, 2)
        for width in [336, 272] {
            store.display.options.width = width
            panels.resizeOverview()
            for window in windows {
                let root = try XCTUnwrap(window.contentView)
                root.layoutSubtreeIfNeeded()
                XCTAssertEqual(window.animationBehavior, .none)
                XCTAssertEqual(root.subviews.first?.frame, root.bounds)
                XCTAssertEqual(root.bounds.width, window.title == "PulseBar · 详情" ? 440 : CGFloat(width))
            }
        }
    }

    @MainActor func testSensorScrollResetsWhenSwitchingSections() throws {
        func pump(_ seconds: TimeInterval) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }
        let store = MonitorStore()
        let item = NSStatusBar.system.statusItem(withLength: 173)
        let panels = PanelCoordinator(store: store, statusItem: item)
        store.isPinned = true
        store.start()
        defer {
            panels.hideAll()
            store.stop()
            NSStatusBar.system.removeStatusItem(item)
        }
        panels.showDetail(.system, focus: false)
        for _ in 0..<60 where store.snapshot == nil { pump(0.05) }
        pump(0.3)
        let root = try XCTUnwrap(NSApp.windows.first { $0.isVisible && $0.title == "PulseBar · 详情" }?.contentView)
        func scrollView(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews {
                if let scroll = scrollView(child) { return scroll }
            }
            return nil
        }
        let scroll = try XCTUnwrap(scrollView(root))
        let document = try XCTUnwrap(scroll.documentView)
        let top = scroll.contentView.bounds.minY
        for _ in 0..<4 {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, document.bounds.height - scroll.contentView.bounds.height)))
            scroll.reflectScrolledClipView(scroll.contentView)
            pump(0.1)
        }
        XCTAssertGreaterThan(abs(scroll.contentView.bounds.minY - top), 20)
        XCTAssertEqual(scroll.contentView.bounds.maxY, document.bounds.maxY, accuracy: 2)
        panels.showDetail(.memory, focus: false)
        pump(0.35)
        let updated = try XCTUnwrap(scrollView(root))
        XCTAssertEqual(updated.contentView.bounds.minY, top, accuracy: 2)
        panels.showDetail(.system, focus: false)
        pump(0.3)
        let returned = try XCTUnwrap(scrollView(root))
        XCTAssertEqual(returned.contentView.bounds.minY, top, accuracy: 2)
    }

    @MainActor func testRevisitAndProcessNavigationUseOnlyOneAttachedPage() throws {
        let store = MonitorStore()
        let item = NSStatusBar.system.statusItem(withLength: 173)
        let panels = PanelCoordinator(store: store, statusItem: item)
        store.isPinned = true
        defer {
            panels.hideAll()
            NSStatusBar.system.removeStatusItem(item)
        }
        panels.showDetail(.cpu, focus: false)
        let root = try XCTUnwrap(NSApp.windows.first { $0.isVisible && $0.title == "PulseBar · 详情" }?.contentView)
        let cpu = try XCTUnwrap(root.subviews.first)
        panels.showDetail(.network, focus: false)
        let network = try XCTUnwrap(root.subviews.first)
        XCTAssertNil(cpu.window)
        panels.showDetail(.memory, focus: false)
        XCTAssertNil(network.window)
        panels.showDetail(.network, focus: false)
        XCTAssertTrue(root.subviews.first === network)
        panels.showDetail(.memory, focus: false)
        store.showProcesses()
        XCTAssertEqual(root.subviews.count, 1)
        XCTAssertTrue(root.subviews.first === cpu)
        XCTAssertEqual(store.cpuTab, .processes)
    }

    // Opt in with PB_TIMING=1. Excludes pointer dwell and display scanout.
    @MainActor func testNavigation() async throws {
        guard ProcessInfo.processInfo.environment["PB_TIMING"] != nil else { return }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = MonitorStore(archiveURL: directory.appendingPathComponent("history.sqlite"))
        let item = NSStatusBar.system.statusItem(withLength: 173)
        let panels = PanelCoordinator(store: store, statusItem: item)
        store.isPinned = true
        store.start()
        defer {
            store.stop()
            panels.hideAll()
            NSStatusBar.system.removeStatusItem(item)
            try? FileManager.default.removeItem(at: directory)
        }
        try await Task.sleep(for: .seconds(1))
        let cycle: [MonitorSection?] = [.cpu, .memory, .network, .disk, .system, .battery]
        for section in [nil] + cycle + cycle + cycle {
            let start = CACurrentMediaTime()
            if let section { panels.showDetail(section, focus: false) }
            else { panels.showOverview() }
            let windows = NSApp.windows.compactMap { $0 as? MonitorPanel }.filter(\.isVisible)
            let setup = CACurrentMediaTime()
            var layout = 0.0, display = 0.0, overview = 0.0
            for window in windows {
                let before = CACurrentMediaTime()
                window.contentView?.layoutSubtreeIfNeeded()
                let middle = CACurrentMediaTime()
                window.displayIfNeeded()
                let end = CACurrentMediaTime()
                layout += middle - before
                display += end - middle
                if window.title == "PulseBar · 系统概览" { overview = end - before }
            }
            let flush = CACurrentMediaTime()
            CATransaction.flush()
            let end = CACurrentMediaTime()
            let phases = [end - start, setup - start, layout, display, end - flush, overview]
            print("TIMING", section?.rawValue ?? "overview", phases.map { String(format: "%.2f", $0 * 1000) }.joined(separator: " "))
            XCTAssertEqual(windows.count, section == nil ? 1 : 2)
            if let section { XCTAssertEqual(store.activeSection, section) }
            try await Task.sleep(for: .milliseconds(150))
        }
    }
}
