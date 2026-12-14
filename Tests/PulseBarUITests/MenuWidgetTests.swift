import AppKit
import XCTest
@testable import PulseBar

final class MenuWidgetTests: XCTestCase {
    func testIndependentWidgetsAndModuleToggles() throws {
        var options = MenuOptions()
        XCTAssertEqual(options.active(DisplayPreferences.combined).map(\.metric), [.cpu,.memory,.disk,.network])
        var external = MenuWidget(.disk)
        external.style = .free
        external.device = "external"
        options.widgets = [external, MenuWidget(.cpu), MenuWidget(.disk)]
        XCTAssertEqual(options.active([.disk]).map(\.device), ["external", ""])
        XCTAssertEqual(options.active([.cpu, .network]).map(\.metric), [.cpu,.network])
        XCTAssertEqual(try JSONDecoder().decode(MenuOptions.self, from: JSONEncoder().encode(options)), options)
        XCTAssertTrue(options.isValid)
        options.widgets.append(external)
        XCTAssertFalse(options.isValid)
        options.widgets = [external]
        options.widgets[0].width = -1
        XCTAssertFalse(options.isValid)
    }

    func testConditionsAndTemplate() {
        var widget = MenuWidget(.cpu)
        widget.condition = .above
        XCTAssertFalse(widget.visible(value: nil, ac: nil))
        XCTAssertFalse(widget.visible(value: 70, ac: false))
        XCTAssertTrue(widget.visible(value: 70.01, ac: true))
        widget.condition = .battery
        XCTAssertFalse(widget.visible(value: 70, ac: nil))
        XCTAssertTrue(widget.visible(value: 70, ac: false))
        widget.pattern = "{disk.alias} {disk.free}"
        XCTAssertEqual(widget.expanded(["disk.alias": "A{disk.free}", "disk.free": "20 GB"]), "A{disk.free} 20 GB")
        XCTAssertNil(widget.expanded([:]))
        widget.pattern = "x{"
        XCTAssertNil(widget.expanded([:]))
    }

    @MainActor func testRenderingAndHiddenFallback() async throws {
        let store = MonitorStore()
        let appearance = try XCTUnwrap(NSAppearance(named: .aqua))
        var first = MenuWidget(.disk)
        first.width = 60
        first.style = .free
        var second = MenuWidget(.fan)
        second.width = 48
        store.display.menu = [.disk,.system]
        store.display.options.menuBar = MenuOptions(widgets: [first,second], spacing: 3)
        XCTAssertEqual(StatusItemRenderer.render(store: store, appearance: appearance, selected: false).size.width, 111)
        first.condition = .available
        second.condition = .battery
        store.display.options.menuBar.widgets = [first,second]
        let fallback = StatusItemRenderer.render(store: store, appearance: appearance, selected: true)
        XCTAssertGreaterThan(fallback.size.width, 0)
        XCTAssertEqual(fallback.accessibilityDescription, "PulseBar")
    }
}
