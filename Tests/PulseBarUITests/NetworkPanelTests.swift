import AppKit
import XCTest
@testable import PulseBar

final class NetworkPanelTests: XCTestCase {
    func testProxyParsingExcludesSecretsAndDisabledEntries() {
        let config = NetworkSettings(proxies: [
            "HTTPEnable": 0, "HTTPProxy": "localhost", "HTTPPort": 80,
            "HTTPSEnable": 1, "HTTPSProxy": "::1", "HTTPSPort": 3128,
            "SOCKSEnable": 1, "SOCKSProxy": "user:password@host", "SOCKSPort": 8080,
            "ProxyAutoConfigEnable": 1
        ])
        XCTAssertEqual(config.https, "[::1]:3128")
        XCTAssertNil(config.http)
        XCTAssertNil(config.socks)
        XCTAssertTrue(config.pac)
    }

    @MainActor func testOnlyExplicitComparisonRequestsSecondPath() async {
        let model = NetworkPanelModel()
        var requests: [Bool] = []
        let fetch: (Bool) async throws -> PublicIPInfo = { direct in
            requests.append(direct)
            return PublicIPInfo(ip: direct ? "192.0.2.1" : "192.0.2.2", region: nil, isp: nil, asn: nil)
        }
        await model.lookup(compare: false, fetch: fetch)
        XCTAssertEqual(requests, [false])
        XCTAssertNil(model.direct)
        await model.lookup(compare: true, fetch: fetch)
        XCTAssertEqual(requests, [false, false, true])
        XCTAssertEqual(model.direct?.ip, "192.0.2.1")
        model.update(route: "en1", settings: NetworkSettings())
        XCTAssertNil(model.system)
        XCTAssertNil(model.direct)
        await model.lookup(compare: true) { direct in
            model.update(route: "en2", settings: NetworkSettings())
            return try await fetch(direct)
        }
        XCTAssertEqual(requests.count, 4)
        XCTAssertNil(model.system)
        XCTAssertFalse(model.loading)
    }

    @MainActor func testNetworkTabsAndDeveloperVisibility() async throws {
        let store = MonitorStore(developerMode: DeveloperMode(enabled: false))
        let item = NSStatusBar.system.statusItem(withLength: 173)
        let coordinator = PanelCoordinator(store: store, statusItem: item)
        store.isPinned = true
        store.start()
        defer {
            store.stop()
            coordinator.hideAll()
            NSStatusBar.system.removeStatusItem(item)
        }
        coordinator.showDetail(.developer, focus: false)
        XCTAssertEqual(store.panelState, .hidden)
        coordinator.showDetail(.network, focus: false)
        for _ in 0..<50 where store.snapshot == nil { try await Task.sleep(for: .milliseconds(50)) }
        let windows = NSApp.windows.filter { $0.isVisible && $0 is MonitorPanel }
        let overview = try XCTUnwrap(windows.first { $0.title.contains("概览") })
        let detail = try XCTUnwrap(windows.first { $0.title.contains("详情") })
        let root = try XCTUnwrap(detail.contentView)
        func picker(_ view: NSView) -> NSSegmentedControl? {
            if let c = view as? NSSegmentedControl, c.segmentCount == NetworkTab.allCases.count { return c }
            for child in view.subviews { if let c = picker(child) { return c } }
            return nil
        }
        var rect: NSRect?
        for (index, tab) in NetworkTab.allCases.enumerated() {
            store.networkTab = tab
            try await Task.sleep(for: .milliseconds(350))
            root.layoutSubtreeIfNeeded()
            let control = try XCTUnwrap(picker(root))
            XCTAssertEqual(control.selectedSegment, index)
            let current = control.convert(control.bounds, to: nil)
            if let rect { XCTAssertEqual(rect, current) } else { rect = current }
            if let output = ProcessInfo.processInfo.environment["PB_NETWORK_RENDER"] {
                let bitmap = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: root.bounds))
                root.cacheDisplay(in: root.bounds, to: bitmap)
                let image = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try image.write(to: URL(fileURLWithPath: output).appendingPathComponent("network-\(index).png"))
            }
        }
        let original = overview.frame
        store.applyDeveloperMode(DeveloperMode(enabled: true))
        coordinator.resizeOverview()
        XCTAssertGreaterThan(overview.frame.height, original.height)
        XCTAssertEqual(overview.frame.maxY, original.maxY)
        coordinator.showDetail(.developer, focus: false)
        XCTAssertEqual(store.activeSection, .developer)
        store.applyDeveloperMode(DeveloperMode(enabled: false))
        coordinator.resizeOverview()
        XCTAssertEqual(overview.frame, original)
        XCTAssertEqual(store.activeSection, .cpu)
    }
}
