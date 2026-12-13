import XCTest
@testable import MonitorCore

final class ExtendedMetricsTests: XCTestCase {
    func testActiveFrequencyWeightedByResidency() {
        XCTAssertEqual(ChipMetrics.average([(600, 1), (1800, 3)]), 1500)
        XCTAssertNil(ChipMetrics.average([(600, 0)]))
        XCTAssertNil(ChipMetrics.average([(600, -1), (1800, 3)]))
        XCTAssertNil(ChipMetrics.average([(0, 1)]))
    }

    func testSnapshotAndProcessCounters() throws {
        let sampler = SystemSampler()
        let first = sampler.sample()
        XCTAssertTrue(first.chip.watts.isEmpty)
        XCTAssertTrue(first.chip.activeMHz.isEmpty)
        let snapshot = sampler.sample()
        let vm = try XCTUnwrap(snapshot.memory.details)
        XCTAssertLessThanOrEqual(vm.app, snapshot.memory.total)
        let copy = try JSONDecoder().decode(SystemSnapshot.self, from: JSONEncoder().encode(snapshot))
        XCTAssertEqual(copy.memory.details?.pageins, vm.pageins)
        XCTAssertEqual(copy.storage.drives.count, snapshot.storage.drives.count)
        XCTAssertEqual(copy.links.interfaces.count, snapshot.links.interfaces.count)
        let current = try XCTUnwrap(ProcessSampler().sample().first { $0.identity.pid == getpid() })
        XCTAssertGreaterThan(try XCTUnwrap(current.threads), 0)
        XCTAssertGreaterThan(try XCTUnwrap(current.footprint), 0)
        XCTAssertNotNil(current.diskRead)
        XCTAssertNotNil(current.diskWritten)
    }
}
