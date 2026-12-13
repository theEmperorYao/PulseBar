import XCTest
import MonitorCore
import SwiftUI
@testable import PulseBar

final class DeveloperHistoryTests: XCTestCase {
    func testOptInRetentionAndDelete() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = dir.appendingPathComponent("developer.sqlite")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: dir.lastPathComponent))
        defer { defaults.removePersistentDomain(forName: dir.lastPathComponent); try? FileManager.default.removeItem(at: dir) }
        let recorder = DeveloperRecorder(url: url, defaults: defaults)
        recorder.observe([], value: .empty, time: 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        defaults.set(true, forKey: DevPref.recording)
        let sample = (1...15).map { index in
            ProcessReading(identity: ProcessIdentity(pid: Int32(index), startTime: 1, uid: index == 1 ? geteuid()+1 : geteuid()),
                           name: "worker", executablePath: "/never/save", cpuPercent: 90, residentBytes: 100, canTerminate: false, restrictionReason: nil)
        }
        for time in stride(from: 5, through: 125, by: 5) { recorder.observe(sample, value: .empty, time: time) }
        let db = try XCTUnwrap(recorder.archive)
        XCTAssertFalse(db.failed)
        let points = db.read(DevPoint.self, kind: 5, since: 0, through: 125)
        XCTAssertEqual(points.count, 25)
        XCTAssertEqual(points.first?.leaders.count, 10)
        XCTAssertEqual(points.first?.leaders.first?.id.pid, 2)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(points), as: UTF8.self).contains("never"))
        XCTAssertEqual(recorder.feed.alerts.count, 14)
        XCTAssertEqual(db.read(DeveloperEvent.self, kind: 0, since: 0, through: 125).count, 14)
        defaults.set(false, forKey: DevPref.recording)
        recorder.observe(sample, value: .empty, time: 130)
        XCTAssertTrue(db.read(DevPoint.self, kind: 5, since: 126, through: 130).isEmpty)
        db.prune(3800)
        XCTAssertTrue(db.read(DevPoint.self, kind: 5, since: 0, through: 3800).isEmpty)
        XCTAssertEqual(db.read(DevPoint.self, kind: 60, since: 0, through: 3800).count, 2)
        recorder.clear()
        XCTAssertTrue(recorder.feed.alerts.isEmpty)
        XCTAssertTrue(db.read(DevPoint.self, kind: 60, since: 0, through: 3800).isEmpty)
        XCTAssertTrue(db.read(DeveloperEvent.self, kind: 0, since: 0, through: 3800).isEmpty)
        XCTAssertFalse(db.failed)
    }

    func testInterruptedAndReusedPIDNeverTriggerContinuousAlert() {
        let recorder = DeveloperRecorder(url: nil)
        for time in stride(from: 0, through: 100, by: 5) where !(35...50).contains(time) {
            let item = ProcessReading(identity: .init(pid: 421, startTime: time < 25 ? 1 : 2, uid: geteuid()), name: "worker",
                                      executablePath: "", cpuPercent: 99, residentBytes: 1024, canTerminate: false, restrictionReason: nil)
            recorder.observe([item], value: .empty, time: time)
        }
        XCTAssertTrue(recorder.feed.alerts.isEmpty)
    }

    @MainActor func testInlineActionsAndDeveloperLayout() async throws {
        let store = MonitorStore()
        store.panelState = .detail
        store.cpuTab = .processes
        let ready = expectation(description: "sample")
        ready.assertForOverFulfill = false
        store.onSample = { ready.fulfill() }
        store.start()
        defer { store.stop() }
        await fulfillment(of: [ready], timeout: 6)
        store.onSample = nil
        let p = try XCTUnwrap(store.processes.first { $0.canTerminate })
        store.selectProcess(p)
        store.search = String(p.id.pid)
        XCTAssertEqual(store.selectedProcess?.identity, p.identity)
        let view = DetailView(store: store, enter: {_ in}, close: {}, action: {_,_ in XCTFail("No process actions during preview") })
            .frame(width: 440, height: 600).background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 440, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        for tab in ["process","ports","dashboard"] {
            if tab != "process" {
                store.activeSection = .developer
                store.developerTab = try XCTUnwrap(DeveloperTab(rawValue: tab))
            }
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.bounds.width, 440)
            if let path = ProcessInfo.processInfo.environment["PB_DEV_PREVIEW"] {
                try await Task.sleep(for: .seconds(1))
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path + "/" + tab + ".png"))
            }
        }
    }
}
