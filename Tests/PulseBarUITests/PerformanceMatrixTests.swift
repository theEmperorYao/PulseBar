import XCTest
import AppKit
import MonitorCore
@testable import PulseBar

final class PerformanceMatrixTests: XCTestCase {
    @MainActor func testPanelMatrix() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let pages = env["PB_MATRIX"] else { return }
        let seconds = max(5, Int(env["PB_SECONDS"] ?? "") ?? 15)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = MonitorStore(archiveURL: directory.appendingPathComponent("history.sqlite"))
        let item = NSStatusBar.system.statusItem(withLength: 173)
        let panels = PanelCoordinator(store: store, statusItem: item)
        var samples = 0
        store.onSample = { [weak store] in
            guard let s = store?.snapshot else { return }
            samples += 1
            item.button?.image = StatusItemRenderer.image(cores: s.cpu.cores.map(\.usage), usage: s.cpu.usage,
                memoryFraction: Double(s.memory.used) / Double(max(1,s.memory.total)),
                diskUsedFraction: 1 - Double(s.disk.available) / Double(max(1,s.disk.total)),
                downloadBytesPerSecond: s.network.downloadBytesPerSecond, uploadBytesPerSecond: s.network.uploadBytesPerSecond)
        }
        store.start()
        defer {
            store.stop()
            panels.hideAll()
            NSStatusBar.system.removeStatusItem(item)
            try? FileManager.default.removeItem(at: directory)
        }
        func cpu(_ who: Int32) -> Double {
            var r = rusage()
            getrusage(who, &r)
            return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec)/1e6
        }
        for page in pages.components(separatedBy: ",") {
            if page == "hidden" { panels.hideAll() }
            else {
                store.isPinned = true
                if page == "summary" { panels.hideAll(); store.isPinned = true; panels.showOverview() }
                else if let tab = DeveloperTab(rawValue: page) {
                    store.developerTab = tab
                    panels.showDetail(.developer, focus: false)
                } else {
                    store.cpuTab = ["cores": .cores, "gpu": .gpu, "energy": .energy, "processes": .processes][page] ?? .overview
                    let section = MonitorSection(rawValue: page) ?? (store.cpuTab == .overview ? nil : .cpu)
                    panels.showDetail(try XCTUnwrap(section), focus: false)
                }
            }
            try await Task.sleep(for: .seconds(2))
            let start = ProcessInfo.processInfo.systemUptime, before = cpu(RUSAGE_SELF), child = cpu(RUSAGE_CHILDREN)
            let n = samples
            try await Task.sleep(for: .seconds(seconds))
            let duration = ProcessInfo.processInfo.systemUptime - start
            let load = 100 * (cpu(RUSAGE_SELF) - before) / duration
            let extra = 100 * (cpu(RUSAGE_CHILDREN) - child) / duration
            var usage = rusage_info_v2()
            _ = withUnsafeMutablePointer(to: &usage) { p in
                p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V2, $0) }
            }
            let line = "MATRIX \(page) " + String(format: "%.2f %.2f %.1f", load, extra, Double(usage.ri_phys_footprint)/1048576) + " ticks \(samples-n)\n"
            FileHandle.standardError.write(Data(line.utf8))
            XCTAssertEqual(store.panelState, page == "hidden" ? .hidden : page == "summary" ? .overview : .detail)
            if let tab = DeveloperTab(rawValue: page) {
                XCTAssertEqual(store.activeSection, .developer)
                XCTAssertEqual(store.developerTab, tab)
            } else if page != "hidden" && page != "summary" {
                XCTAssertEqual(store.activeSection, MonitorSection(rawValue: page) ?? .cpu)
            }
            XCTAssertGreaterThanOrEqual(samples-n, seconds-1)
            let windows = NSApp.windows.compactMap { $0 as? MonitorPanel }.filter(\.isVisible)
            XCTAssertEqual(windows.count, page == "hidden" ? 0 : page == "summary" ? 1 : 2)
            if let output = env["PB_RENDER_DIR"], page == "cpu" {
                for window in windows {
                    let view = try XCTUnwrap(window.contentView)
                    let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    let image = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    let name = view.bounds.width > 300 ? "cpu-detail" : "overview"
                    try image.write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
                }
            }
        }
    }
}
