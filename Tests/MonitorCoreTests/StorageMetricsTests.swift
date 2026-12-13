import XCTest
@testable import MonitorCore

final class StorageMetricsTests: XCTestCase {
    func testCounterRatesAndDiscontinuities() throws {
        let initial = StorageCounters(readBytes: 100, writtenBytes: 200, reads: 10, writes: 20)
        let final = StorageCounters(readBytes: 300, writtenBytes: 260, reads: 30, writes: 25)
        let rates = try XCTUnwrap(final.rates(since: initial, elapsed: 2))
        XCTAssertEqual(rates.readBytes, 100)
        XCTAssertEqual(rates.writtenBytes, 30)
        XCTAssertEqual(rates.reads, 10)
        XCTAssertEqual(rates.writes, 2.5)
        XCTAssertNil(initial.rates(since: final, elapsed: 1))
        XCTAssertNil(initial.rates(since: nil, elapsed: 1))
        XCTAssertNil(final.rates(since: initial, elapsed: 0))
        XCTAssertEqual(initial.rates(since: initial, elapsed: 1)?.reads, 0)
    }

    func testHealthRequiresVerifiedUnitsAndKeys() throws {
        let info: [String: Any] = ["SMARTStatus": "Verified", "SMARTDeviceSpecificKeysMayVaryNotGuaranteed": [
            "TEMPERATURE": 304, "PERCENTAGE_USED": 4, "AVAILABLE_SPARE": 101,
            "MEDIA_ERRORS_0": 0, "MEDIA_ERRORS_1": 0, "POWER_ON_HOURS_0": 10, "POWER_ON_HOURS_1": 1]]
        let health = try XCTUnwrap(StorageHealth(info: info, nvme: true))
        XCTAssertEqual(try XCTUnwrap(health.temperatureC), 30.85, accuracy: 0.001)
        XCTAssertEqual(health.percentageUsed, 4)
        XCTAssertEqual(health.mediaErrors, 0)
        XCTAssertNil(health.hours)
        XCTAssertNil(health.spare)
        XCTAssertNil(StorageHealth(info: info, nvme: false)?.temperatureC)
        XCTAssertNil(StorageHealth(info: [:], nvme: true))
    }
}
