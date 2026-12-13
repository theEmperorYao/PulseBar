import XCTest
import MonitorCore
@testable import PulseBar

final class DeveloperModeTests: XCTestCase {
    func testFirstLaunchStaysOffAndUpgradePreservesDeveloperFeatures() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertFalse(DeveloperMode(defaults: defaults, previouslyLaunched: false).enabled)
        XCTAssertFalse(DeveloperMode(defaults: defaults, previouslyLaunched: true).enabled)
        defaults.removePersistentDomain(forName: suite)
        var mode = DeveloperMode(defaults: defaults, previouslyLaunched: true)
        XCTAssertEqual(mode.tabs, DeveloperTab.allCases)

        mode.toggle(.listeners)
        mode.toggle(.docker)
        mode.enabled = false
        mode.save(to: defaults)
        var restored = DeveloperMode(defaults: defaults, previouslyLaunched: true)
        XCTAssertTrue(restored.tabs.isEmpty)
        restored.enabled = true
        XCTAssertEqual(restored.tabs, [.jvm, .history, .alerts, .dashboard, .pods])
        for module in DeveloperModule.allCases where restored.includes(module) {
            restored.toggle(module)
        }
        XCTAssertEqual(restored.tabs, [.pods])
        XCTAssertFalse(restored.canToggle(.pods))
    }

    @MainActor func testCurrentModuleFallbackAndNormalProcessNavigation() async {
        let store = MonitorStore()
        var mode = store.developerMode
        store.activeSection = .developer
        store.developerTab = .services
        mode.toggle(.listeners)
        store.applyDeveloperMode(mode)
        XCTAssertEqual(store.developerTab, .docker)
        mode.enabled = false
        store.applyDeveloperMode(mode)
        XCTAssertFalse(store.visibleSections.contains(.developer))
        XCTAssertTrue(store.developerTabs.isEmpty)
        XCTAssertEqual(store.activeSection, .cpu)
        store.showProcesses()
        XCTAssertEqual(store.cpuTab, .processes)
        mode.enabled = true
        store.applyDeveloperMode(mode)
        XCTAssertEqual(store.developerTab, .docker)
        XCTAssertFalse(store.developerTabs.contains(.ports))
    }

    func testDisabledModeDetachesRecorder() {
        let worker = SamplingWorker()
        var mode = DeveloperMode()
        worker.configureDeveloper(mode, url: nil)
        XCTAssertNotNil(worker.recorder)
        mode.enabled = false
        worker.configureDeveloper(mode, url: nil)
        XCTAssertNil(worker.recorder)
        mode.enabled = true
        mode.toggle(.alerts)
        mode.toggle(.history)
        worker.configureDeveloper(mode, url: nil)
        XCTAssertNil(worker.recorder)
    }

    func testSubmodulesStopRecordingAndRejectStaleSignals() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: dir.lastPathComponent))
        defer {
            defaults.removePersistentDomain(forName: dir.lastPathComponent)
            try? FileManager.default.removeItem(at: dir)
        }
        defaults.set(true, forKey: DevPref.recording)
        let recorder = DeveloperRecorder(url: dir.appendingPathComponent("dev.sqlite"), defaults: defaults)
        var mode = DeveloperMode()
        mode.toggle(.docker)
        mode.toggle(.jvm)
        recorder.configure(mode)
        recorder.observe([], value: .empty, time: 0)
        recorder.event("docker.status", "docker", time: 0)
        recorder.event("jvm-1", "java", time: 0)
        XCTAssertTrue(recorder.feed.alerts.isEmpty)
        mode.toggle(.alerts)
        recorder.configure(mode)
        recorder.event("disk", "disk", time: 5)
        recorder.observe([], value: .empty, time: 5)
        XCTAssertTrue(recorder.feed.alerts.isEmpty)
        mode.toggle(.history)
        recorder.configure(mode)
        recorder.observe([], value: .empty, time: 10)
        XCTAssertNil(recorder.archive)
        XCTAssertTrue(defaults.bool(forKey: DevPref.recording))
        mode.toggle(.history)
        recorder.configure(mode)
        recorder.observe([], value: .empty, time: 15)
        let archive = try XCTUnwrap(recorder.archive)
        XCTAssertEqual(archive.read(DevPoint.self, kind: 5, since: 0, through: 15).map(\.time), [0, 5, 15])
    }
}
