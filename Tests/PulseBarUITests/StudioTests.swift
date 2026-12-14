import XCTest
import MonitorCore
@testable import PulseBar

final class StudioTests: XCTestCase {
    func testRulesOnlyAlertOnceAfterDelayRespectCooldownAndRecover() {
        let o = RuleOptions()
        var t = RuleTimer()
        XCTAssertNil(t.evaluate(true, now: 0, options: o))
        XCTAssertNil(t.evaluate(nil, now: 29, options: o))
        XCTAssertNil(t.evaluate(true, now: 30, options: o))
        XCTAssertEqual(t.evaluate(true, now: 60, options: o), .alert)
        XCTAssertNil(t.evaluate(true, now: 70, options: o))
        XCTAssertEqual(t.evaluate(false, now: 71, options: o), .recovery)
        XCTAssertNil(t.evaluate(true, now: 72, options: o))
        XCTAssertNil(t.evaluate(true, now: 1800, options: o))
        XCTAssertEqual(t.evaluate(true, now: 1860, options: o), .alert)
    }

    func testRoundTripAndOldConfig() throws {
        let old = Data("""
        {"menu":["cpu"],"panel":["disk"],"hiddenVolumes":[],"primary":"/","tint":"薄荷","seconds":2}
        """.utf8)
        var prefs = try JSONDecoder().decode(DisplayPreferences.self, from: old)
        XCTAssertTrue(prefs.validProfile)
        XCTAssertEqual(prefs.menu, [.cpu])
        prefs.options.menuBar.widgets = [MenuWidget(.cpu)]
        prefs.options.rules.temperature = true
        prefs.options.sampling.boost = false
        prefs.options.order.reverse()
        prefs.diskOptions.aliases["/"] = "Mac"
        let exported = try JSONEncoder().encode(prefs)
        XCTAssertEqual(try JSONDecoder().decode(DisplayPreferences.self, from: exported), prefs)
        prefs.options.order.append(.disk)
        XCTAssertFalse(prefs.validProfile)
        prefs.options.order = MonitorSection.allCases
        prefs.options.sampling.intervals.hardware = 0
        XCTAssertFalse(prefs.validProfile)
    }

    @MainActor func testPanelReorderAndResourceUnits() async {
        let store = MonitorStore(developerMode: DeveloperMode(enabled: false))
        store.display.options.order.reverse()
        XCTAssertEqual(store.visibleSections.first, .battery)
        XCTAssertEqual(store.visibleSections.last, .cpu)
        store.display.options.fahrenheit = true
        store.display.options.networkBits = true
        XCTAssertEqual(store.style.temperature(0), "32.0°F")
        XCTAssertEqual(store.style.speed(1_000_000), "8.0 Mb/s")
        XCTAssertEqual(store.style.speed(nil), "—")
    }
}
