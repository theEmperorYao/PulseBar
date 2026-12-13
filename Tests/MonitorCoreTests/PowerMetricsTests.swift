import XCTest
@testable import MonitorCore

final class PowerMetricsTests: XCTestCase {
    func testConnectedPowerScalesMilliUnitsAndIgnoresUnknownTime() {
        let reading = PowerMetrics(properties: [
            "ExternalConnected": true, "IsCharging": true, "AvgTimeToFull": 65535,
            "PowerTelemetryData": ["SystemLoad": 12995, "SystemVoltageIn": 19978,
                                   "SystemCurrentIn": 652, "SystemPowerIn": 12995],
            "AdapterDetails": ["Watts": 90], "BatteryData": ["NominalChargeCapacity": 8000, "DesignCapacity": 10000],
            "InstantAmperage": 0, "Voltage": 11981, "CycleCount": 0
        ], peripherals: [])
        XCTAssertEqual(reading.cycles, 0)
        XCTAssertEqual(reading.nominalPercent, 80)
        XCTAssertEqual(reading.adapterWatts, 90)
        XCTAssertEqual(reading.batteryAmps, 0)
        XCTAssertEqual(reading.batteryVolts, 11.981)
        XCTAssertEqual(reading.inputAmps, 0.652)
        XCTAssertEqual(reading.inputVolts, 19.978)
        XCTAssertEqual(reading.inputWatts, 12.995)
        XCTAssertEqual(reading.systemWatts, 12.995)
        XCTAssertNil(reading.minutesToFull)
    }

    func testDischargeHandlesUnsignedEncodingAndStaleAdapter() {
        let reading = PowerMetrics(properties: [
            "ExternalConnected": false, "IsCharging": false, "AvgTimeToEmpty": 155,
            "InstantAmperage": NSNumber(value: UInt32(bitPattern: -1200)),
            "PowerTelemetryData": ["SystemPowerIn": 12000], "AdapterDetails": ["Watts": 90],
            "BatteryData": ["NominalChargeCapacity": 8000, "DesignCapacity": 0]
        ], peripherals: [])
        XCTAssertNil(reading.inputWatts)
        XCTAssertNil(reading.adapterWatts)
        XCTAssertNil(reading.nominalPercent)
        XCTAssertEqual(reading.batteryAmps, -1.2)
        XCTAssertEqual(reading.minutesToEmpty, 155)
    }
}
