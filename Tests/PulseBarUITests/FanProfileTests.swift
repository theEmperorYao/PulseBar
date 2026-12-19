import XCTest
import SwiftUI
@testable import PulseBar
@testable import FanControlIPC

private final class MockFans: NSObject, FanControlXPC {
    var targets: [Int: Double] = [:]
    var writes = 0
    var fail: Int?
    var holdReply = false
    var finishWrite: (() -> Void)?
    var status: FanControlStatus {
        let fans = [0, 1].map { id in
            FanControlCapability(id: id, name: id == 0 ? "左风扇" : "右风扇", currentRPM: 0, minimumRPM: 1499,
                maximumRPM: id == 0 ? 4296 : 4744, mode: targets[id] == nil ? .automatic : .manual,
                targetRPM: targets[id] ?? 0, canControl: true, unavailableReason: nil)
        }
        return FanControlStatus(fans: fans, helperVersion: "mock", leaseRemainingSeconds: targets.isEmpty ? nil : 8)
    }
    func getStatus(reply: @escaping (Data) -> Void) { reply(FanControlResponse(status: status).encoded()) }
    func takeOver(fanIndex: Int, observedRPM: Double, rpm: Double, reply: @escaping (Data) -> Void) {
        guard targets[fanIndex] == observedRPM else { return XCTFail("stale takeover") }
        setTargetRPM(fanIndex: fanIndex, rpm: rpm, reply: reply)
    }
    func heartbeat(reply: @escaping (Data) -> Void) { getStatus(reply: reply) }
    func setAutomatic(fanIndex: Int, reply: @escaping (Data) -> Void) {
        targets[fanIndex] = nil
        getStatus(reply: reply)
    }
    func setTargetRPM(fanIndex: Int, rpm: Double, reply: @escaping (Data) -> Void) {
        if fanIndex == fail {
            reply(FanControlResponse(status: status, error: .init(code: "test", message: "拒绝")).encoded())
            return
        }
        writes += 1
        targets[fanIndex] = rpm
        let data = FanControlResponse(status: status, appliedTarget: .init(fanIndex: fanIndex,
            requestedRPM: rpm, effectiveRPM: rpm, wasClamped: false)).encoded()
        if holdReply { finishWrite = { reply(data) } } else { reply(data) }
    }
}

final class FanProfileTests: XCTestCase {
    func testInterpolationAndInvalidCurves() throws {
        var rule = FanProfile()
        rule.kind = .custom
        XCTAssertEqual(rule.fraction(temperature: 20), 0.1)
        XCTAssertEqual(rule.fraction(temperature: 55), 0.3)
        XCTAssertEqual(rule.fraction(temperature: 90), 1)
        XCTAssertNil(rule.fraction(temperature: nil))
        XCTAssertNil(rule.fraction(temperature: .nan))
        rule.degrees[1] = 45
        XCTAssertFalse(rule.valid)
        rule.degrees[1] = 65
        rule.speeds[1] = 0
        XCTAssertFalse(rule.valid)
        for kind in FanProfile.Kind.allCases where kind != .custom {
            rule.kind = kind
            XCTAssertTrue(rule.valid)
            XCTAssertEqual(try JSONDecoder().decode(FanProfile.self, from: JSONEncoder().encode(rule)), rule)
        }
    }

    func testStaleOrHot() {
        XCTAssertTrue(FanSafety.allows(cpu: 60, peak: 75, serious: false, age: 1))
        XCTAssertFalse(FanSafety.allows(cpu: 60, peak: 95, serious: false, age: 1))
        XCTAssertFalse(FanSafety.allows(cpu: 60, peak: 75, serious: true, age: 1))
        XCTAssertFalse(FanSafety.allows(cpu: 60, peak: 75, serious: false, age: 6))
        XCTAssertFalse(FanSafety.allows(cpu: nil, peak: 75, serious: false, age: 1))
    }

    @MainActor func testServiceReplacementChecksBothSidesOfRemoval() async throws {
        var steps: [String] = []
        try await FanServiceRepair.replace(validate: { steps.append("validate") },
            remove: { steps.append("remove") }, install: { steps.append("install") })
        XCTAssertEqual(steps, ["validate", "remove", "validate", "install"])
        for failure in 1...3 {
            var calls = 0
            func next() throws {
                calls += 1
                if calls == failure { throw CocoaError(.fileReadNoPermission) }
            }
            do {
                try await FanServiceRepair.replace(validate: { try next() },
                    remove: { try next() }, install: { XCTFail("unexpected registration") })
                XCTFail("failure should propagate")
            } catch { XCTAssertEqual(calls, failure) }
        }
    }

    #if DEBUG
    @MainActor func testImmediateDragCoalescesWhileBusyAndKeepsLastValue() async throws {
        let mock = MockFans()
        let client = FanControlClient(mock: mock, status: mock.status)
        client.sample(temperatures: ["": 51], peak: 60, time: Date())
        mock.holdReply = true
        client.moveSlider(fanIndex: 0, rpm: 2001)
        XCTAssertEqual(mock.targets, [0: 2001])
        for rpm in 2002...2199 { client.moveSlider(fanIndex: 0, rpm: rpm) }
        client.moveSlider(fanIndex: 1, rpm: 3221)
        XCTAssertEqual(mock.writes, 1)
        XCTAssertEqual(client.sliderTargets, [0: 2199, 1: 3221])
        mock.holdReply = false
        mock.finishWrite?()
        for _ in 0..<60 where !client.sliderTargets.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(mock.targets, [0: 2199, 1: 3221])
        XCTAssertEqual(mock.writes, 3)
        XCTAssertTrue(client.sliderTargets.isEmpty)
        client.setAutomatic(fanIndex: 1)
        XCTAssertEqual(mock.targets, [0: 2199])
        client.disconnect()
    }

    @MainActor func testDragCannotOutliveCancellationOrSensorFailure() async throws {
        let mock = MockFans()
        let client = FanControlClient(mock: mock, status: mock.status)
        client.sample(temperatures: ["": 52], peak: 58, time: Date())
        client.moveSlider(fanIndex: 0, rpm: 1498)
        XCTAssertEqual(mock.writes, 0)
        client.moveSlider(fanIndex: 0, rpm: 2460)
        client.moveSlider(fanIndex: 0, rpm: 2700)
        client.setAutomatic(fanIndex: 0)
        try await Task.sleep(for: .milliseconds(170))
        XCTAssertEqual(mock.writes, 1)
        XCTAssertTrue(mock.targets.isEmpty)
        client.moveSlider(fanIndex: 1, rpm: 2500)
        client.moveSlider(fanIndex: 1, rpm: 2930)
        client.sample(temperatures: ["": 90], peak: 97, time: Date())
        try await Task.sleep(for: .milliseconds(170))
        XCTAssertNil(client.status)
        XCTAssertTrue(client.sliderTargets.isEmpty)
        XCTAssertEqual(mock.writes, 2)
    }

    @MainActor func testSensorClickOpensSlidersWithoutOverviewOrHoverDismissal() async throws {
        let mock = MockFans()
        let client = FanControlClient(mock: mock, status: mock.status)
        let store = MonitorStore(fanClient: client)
        let item = NSStatusBar.system.statusItem(withLength: 215)
        let panels = PanelCoordinator(store: store, statusItem: item)
        defer { panels.hideAll(); NSStatusBar.system.removeStatusItem(item) }
        panels.toggleSensors()
        panels.pointer(true, overview: false)
        panels.pointer(false, overview: false)
        try await Task.sleep(for: .milliseconds(480))
        XCTAssertTrue(store.directSensors)
        XCTAssertEqual(store.activeSection, .system)
        let windows = NSApp.windows.filter { $0.isVisible && $0 is MonitorPanel }
        XCTAssertEqual(windows.count, 1)
        let view = try XCTUnwrap(windows.first?.contentView)
        view.layoutSubtreeIfNeeded()
        func sliders(_ root: NSView) -> [NSSlider] {
            if let slider = root as? NSSlider { return [slider] }
            return root.subviews.flatMap(sliders)
        }
        let controls = sliders(view)
        XCTAssertEqual(controls.count, 2)
        for slider in controls {
            XCTAssertTrue(slider.isEnabled)
            XCTAssertTrue(slider.isContinuous)
            XCTAssertFalse(slider.visibleRect.isEmpty)
        }
        if let path = ProcessInfo.processInfo.environment["PB_SENSOR_SCREEN"] {
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        XCTAssertEqual(mock.writes, 0)
        let left = try XCTUnwrap(controls.first(where: { $0.maxValue == 4296 }))
        client.sample(temperatures: ["": 53], peak: 59, time: Date())
        left.doubleValue = 2411
        XCTAssertTrue(left.sendAction(left.action, to: left.target))
        XCTAssertEqual(mock.targets, [0: 2411])
        left.doubleValue = 2633
        XCTAssertTrue(left.sendAction(left.action, to: left.target))
        panels.toggleSensors()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(mock.targets, [0: 2633])
        client.disconnect()
        XCTAssertFalse(store.directSensors)
        XCTAssertTrue(windows.allSatisfy { !$0.isVisible })
        panels.showOverview()
        panels.toggleSensors()
        panels.hideUnlessPinned()
        XCTAssertEqual(store.panelState, .hidden)
    }

    @MainActor func testSensorMetricPositionsAndPercentages() async throws {
        var fan = MenuWidget(.fan); fan.width = 61
        var temp = MenuWidget(.temperature); temp.width = 41
        let ranges = StatusItemRenderer.sensorRanges([fan, MenuWidget(.cpu), temp], spacing: 4)
        XCTAssertEqual(ranges, [0..<61, 139..<180])
        XCTAssertEqual(FanSpeedSlider.percent(1499, low: 1499, high: 4296), 0)
        XCTAssertEqual(FanSpeedSlider.percent(2898, low: 1499, high: 4296), 50)
        XCTAssertEqual(FanSpeedSlider.percent(4744, low: 1499, high: 4744), 100)
    }

    @MainActor func testRequiresMatchingConfirmation() async {
        let mock = MockFans()
        mock.targets[0] = 1522
        let manual = FanControlCapability(id: 0, name: "左风扇", currentRPM: 1513,
            minimumRPM: 1499, maximumRPM: 4296, mode: .manual, targetRPM: 1522,
            canControl: false, unavailableReason: nil, takeoverRPM: 1522)
        let client = FanControlClient(mock: mock, status: .init(fans: [manual], helperVersion: "mock", leaseRemainingSeconds: nil))
        client.sample(temperatures: ["": 55], peak: 66, time: Date())
        client.applyFixedRPM(2217, fanIndex: 0)
        client.confirmTakeover(fanIndex: 0, observedRPM: 1523, rpm: 2217)
        XCTAssertEqual(mock.writes, 0)
        client.confirmTakeover(fanIndex: 0, observedRPM: 1522, rpm: 2217)
        XCTAssertEqual(mock.targets, [0: 2217])
        client.setAutomatic(fanIndex: 0)
        XCTAssertTrue(mock.targets.isEmpty)
    }

    @MainActor func testExactIndependentTargetsAndRelease() async {
        let mock = MockFans()
        let client = FanControlClient(mock: mock, status: mock.status)
        client.sample(temperatures: ["": 51], peak: 61, time: Date())
        client.applyFixedRPM(2137, fanIndex: 0)
        XCTAssertEqual(mock.targets, [0: 2137])
        client.applyFixedRPM(4591, fanIndex: 1)
        XCTAssertEqual(mock.targets, [0: 2137, 1: 4591])
        client.applyFixedRPM(4591, fanIndex: 0)
        client.applyFixedRPM(1498, fanIndex: 1)
        XCTAssertEqual(mock.writes, 2)
        client.applyFixedRPM(2138, fanIndex: 0)
        XCTAssertEqual(mock.targets, [0: 2138, 1: 4591])
        XCTAssertFalse(client.beginRepair())
        client.setAutomatic(fanIndex: 0)
        XCTAssertEqual(mock.targets, [1: 4591])
        XCTAssertEqual(client.profiles[1]?.fixedRPM, 4591)
        client.sample(temperatures: ["": 75], peak: 84, time: Date())
        XCTAssertEqual(mock.writes, 3)
        client.setAutomatic(fanIndex: 1)
        XCTAssertTrue(mock.targets.isEmpty)
    }

    @MainActor func testPanelRendersWithoutApplyingTargets() async throws {
        let mock = MockFans()
        let client = FanControlClient(mock: mock, status: mock.status)
        let panel = FanControlView(client: client, temperatures: [], visible: false)
            .padding().frame(width: 410).fixedSize(horizontal: false, vertical: true)
            .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: panel)
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(host.bounds.height, 200)
        XCTAssertLessThanOrEqual(host.bounds.width, 410)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if let file = ProcessInfo.processInfo.environment["PULSEBAR_FAN_PREVIEW"] {
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
        }
        XCTAssertEqual(mock.writes, 0)
    }

    @MainActor func testSyncAndIndependentRelease() async {
        let mock = MockFans()
        let client = FanControlClient(mock: mock, status: mock.status)
        client.sample(temperatures: ["": 60], peak: 70, time: Date())
        var rule = FanProfile()
        rule.kind = .fixed
        rule.percent = 100
        client.apply(rule, to: [0, 1])
        XCTAssertEqual(mock.targets, [0: 4296, 1: 4744])
        client.setAutomatic(fanIndex: 1)
        XCTAssertEqual(mock.targets, [0: 4296])
        rule.percent = 0
        client.apply(rule, to: [1])
        XCTAssertEqual(mock.targets, [0: 4296, 1: 1499])
        client.disconnect()
        XCTAssertTrue(client.profiles.isEmpty)
    }

    @MainActor func testCurveReactsToSelectedSensorAndStopsUponLoss() async {
        let mock = MockFans()
        let client = FanControlClient(mock: mock, status: mock.status)
        var rule = FanProfile()
        rule.sensor = "GPU"
        client.sample(temperatures: ["": 60, "GPU": 40], peak: 70, time: Date())
        client.apply(rule, to: [0])
        client.sample(temperatures: ["": 60, "GPU": 40.1], peak: 70, time: Date())
        XCTAssertEqual(mock.writes, 1)
        client.sample(temperatures: ["": 60, "GPU": 85], peak: 85, time: Date())
        XCTAssertEqual(mock.targets[0], 4296)
        client.sample(temperatures: ["": 60], peak: 70, time: Date())
        XCTAssertTrue(client.profiles.isEmpty)
        XCTAssertNil(client.status)
    }

    @MainActor func testRejectedSingleWriteKeepsConnectionAndOtherTarget() async {
        let mock = MockFans()
        let client = FanControlClient(mock: mock, status: mock.status)
        client.sample(temperatures: ["": 55], peak: 67, time: Date())
        client.applyFixedRPM(2513, fanIndex: 1)
        mock.fail = 0
        client.applyFixedRPM(4140, fanIndex: 0)
        XCTAssertNotNil(client.status)
        XCTAssertNil(client.profiles[0])
        XCTAssertEqual(client.profiles[1]?.fixedRPM, 2513)
        XCTAssertTrue(client.message?.contains("拒绝") == true)
        mock.fail = nil
        client.applyFixedRPM(2514, fanIndex: 0)
        XCTAssertEqual(mock.targets, [0: 2514, 1: 2513])
    }

    @MainActor func testSavedSetValidatesBothTargetsBeforeWriting() async throws {
        let mock = MockFans()
        let client = FanControlClient(mock: mock, status: mock.status)
        client.sample(temperatures: ["": 55], peak: 65, time: Date())
        let set = FanSpeedSet(id: UUID(), name: "渲染", speeds: [0: 2315, 1: 4617])
        XCTAssertTrue(set.applies(to: mock.status.fans))
        XCTAssertEqual(FanSpeedSet.decode(try JSONEncoder().encode([set])), [set])
        client.applyFixedSet([0: 2315, 1: 4900])
        client.applyFixedSet([0: 2315])
        XCTAssertEqual(mock.writes, 0)
        client.applyFixedSet(set.speeds)
        XCTAssertEqual(mock.targets, set.speeds.mapValues(Double.init))
        XCTAssertEqual(client.profiles[1]?.fixedRPM, 4617)
        client.setAutomatic(fanIndex: 0)
        XCTAssertEqual(mock.targets, [1: 4617])
    }

    @MainActor func testFanMenuOpensReadOnly() async throws {
        let mock = MockFans()
        let client = FanControlClient(mock: mock, status: mock.status)
        let set = FanSpeedSet(id: UUID(), name: "渲染", speeds: [0: 2315, 1: 4617])
        let menu = FanSpeedMenu(client: client, sets: [set])
            .frame(width: 330, height: 292)
            .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: menu)
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if let file = ProcessInfo.processInfo.environment["PB_SPEED_MENU"] {
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
        }
        XCTAssertEqual(mock.writes, 0)
        XCTAssertEqual(host.bounds.width, 330)
        XCTAssertTrue(client.profiles.isEmpty)
    }

    @MainActor func testOneFanReturnsToAutomaticWithoutDroppingOtherFan() async {
        let mock = MockFans()
        let client = FanControlClient(mock: mock, status: mock.status)
        client.sample(temperatures: ["": 52], peak: 60, time: Date())
        client.applyFixedRPM(2251, fanIndex: 0)
        client.applyFixedRPM(2943, fanIndex: 1)
        mock.targets[0] = nil
        client.refreshStatus()
        XCTAssertNil(client.profiles[0])
        XCTAssertEqual(client.profiles[1]?.fixedRPM, 2943)
        XCTAssertEqual(client.status?.fans[0].mode, .automatic)
        XCTAssertEqual(client.status?.fans[1].mode, .manual)
        XCTAssertEqual(mock.targets, [1: 2943])
        XCTAssertEqual(mock.writes, 2)
        XCTAssertTrue(client.message?.contains("左风扇") == true)
        client.setAutomatic(fanIndex: 1)
        XCTAssertTrue(mock.targets.isEmpty)
    }

    @MainActor func testSecondWriteFailureAndExternalChangesStopControl() async {
        let mock = MockFans()
        mock.fail = 1
        let client = FanControlClient(mock: mock, status: mock.status)
        client.sample(temperatures: ["": 60], peak: 70, time: Date())
        client.apply(FanProfile(), to: [0, 1])
        XCTAssertTrue(client.profiles.isEmpty)
        XCTAssertEqual(client.message, "拒绝")
        let other = MockFans()
        let control = FanControlClient(mock: other, status: other.status)
        control.sample(temperatures: ["": 60], peak: 70, time: Date())
        control.apply(FanProfile(), to: [0])
        other.targets[0] = 3300
        control.refreshStatus()
        XCTAssertTrue(control.profiles.isEmpty)
        XCTAssertEqual(other.writes, 1)
    }
    #endif
}
