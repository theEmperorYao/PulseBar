import XCTest
import MonitorCore
@testable import PulseBar

final class DisplayPreferencesTests: XCTestCase {
    func testMigrationAndPersistence() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("cpu", forKey: "PulseBar.statusLayout")
        var prefs = DisplayPreferences.load(defaults)
        XCTAssertEqual(prefs.menu, [.cpu])
        prefs.menu = [.network, .disk]
        prefs.panel = [.memory]
        prefs.primary = "external"
        prefs.hiddenVolumes = ["other"]
        prefs.tint = .mint
        prefs.seconds = 5
        prefs.save(defaults)
        XCTAssertEqual(DisplayPreferences.load(defaults), prefs)
    }

    func testReconnectByUUIDAndFallback() throws {
        func volume(_ path: String, _ uuid: String) throws -> MountedVolume {
            let data = Data("""
            {"id":"\(path)","uuid":"\(uuid)","local":true,"fileSystem":"apfs","total":100,"available":20}
            """.utf8)
            return try JSONDecoder().decode(MountedVolume.self, from: data)
        }
        let root = try volume("/", "root")
        let backup = try volume("/Volumes/Backup", "backup")
        let external = try volume("/Volumes/New name", "external")
        var prefs = DisplayPreferences()
        prefs.primary = "external"
        XCTAssertEqual(prefs.selected(in: [backup, root])?.id, "/")
        XCTAssertEqual(prefs.selected(in: [root, external])?.name, "New name")
        prefs.hiddenVolumes.insert("external")
        XCTAssertEqual(prefs.selected(in: [root, external])?.id, "/")
    }

    @MainActor func testIndependentMenuAndPanel() async {
        let store = MonitorStore(developerMode: DeveloperMode(enabled: false))
        store.display.panel = [.disk]
        XCTAssertEqual(store.activeSection, .disk)
        XCTAssertEqual(store.visibleSections, [.disk])
        XCTAssertEqual(store.overviewHeight, 148)
        store.machineExpanded = true
        XCTAssertEqual(store.overviewHeight, 226)
        store.machineExpanded = false
        XCTAssertEqual(store.display.menu, DisplayPreferences.combined)
        let image = StatusItemRenderer.image(cores: [], usage: nil, layout: .init(items: [.disk, .network]))
        XCTAssertEqual(image.size.width, 81)
        XCTAssertFalse(image.accessibilityDescription!.contains("CPU"))
    }
}
