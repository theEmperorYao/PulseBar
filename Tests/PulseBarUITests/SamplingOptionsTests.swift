import XCTest
import MonitorCore
@testable import PulseBar

final class SamplingOptionsTests: XCTestCase {
    func testBoostAndBatteryFloor() {
        var policy = SamplingPolicy(panel: .detail, section: .cpu, tab: .gpu)
        policy.options.saveOnBattery = true
        XCTAssertTrue(policy.plan(tick: 1).clients)
        let eco = policy.plan(tick: 1, onBattery: true)
        XCTAssertFalse(eco.clients)
        XCTAssertFalse(eco.hardware)
        XCTAssertFalse(eco.processes)
        let read = policy.plan(tick: 15, onBattery: true)
        XCTAssertTrue(read.processes)
        XCTAssertTrue(read.hardware)
        XCTAssertTrue(read.clients)
        policy.options.boost = false
        XCTAssertFalse(policy.plan(tick: 1).clients)
        policy.options.intervals = .fast
        XCTAssertTrue(policy.plan(tick: 1).clients)
        policy.options.intervals.processes = 30
        XCTAssertEqual(policy.options.effective(onBattery: true).processes, 30)
    }

    func testCustomIntervalsAndValidation() throws {
        var policy = SamplingPolicy()
        policy.options.intervals = .economy
        let ticks = (0..<30).map { policy.plan(tick: $0) }
        XCTAssertEqual(ticks.filter(\.sensors).count, 3)
        XCTAssertEqual(ticks.filter(\.processes).count, 2)
        XCTAssertEqual(ticks.filter(\.memory).count, 6)
        XCTAssertTrue(policy.options.isValid)
        let data = try JSONEncoder().encode(policy.options)
        XCTAssertEqual(try JSONDecoder().decode(SamplingOptions.self, from: data), policy.options)
        policy.options.intervals.processes = 0
        XCTAssertFalse(policy.options.isValid)
    }

    func testRankingAndPausePriority() {
        var options = SamplingOptions()
        XCTAssertFalse(options.shouldRank(last: 1, now: 5, frozen: false))
        XCTAssertTrue(options.shouldRank(last: 1, now: 6, frozen: false))
        XCTAssertFalse(options.shouldRank(last: 1, now: 6, frozen: true))
        options.rankMode = .manual
        XCTAssertFalse(options.shouldRank(last: 1, now: 100, frozen: false))
        options.rankMode = .live
        XCTAssertTrue(options.shouldRank(last: 1, now: 1, frozen: false))
        XCTAssertFalse(options.shouldRank(last: 1, now: 1, frozen: true))
    }

    func testFixedProcessSlotsAndTrafficThreshold() {
        let rows = (1...10).map { pid in
            ProcessReading(identity: .init(pid: Int32(pid), startTime: 1, uid: 501), name: "P",
                           executablePath: "", cpuPercent: 1, residentBytes: 1,
                           canTerminate: false, restrictionReason: nil)
        }
        var summary = StableSlots<ProcessReading>(count: 4)
        var options = SamplingOptions()
        options.cpuCount = 8
        summary.refresh(rows, options: options, memory: false)
        XCTAssertEqual(summary.items.count, 8)
        summary.refreshExisting(Array(rows.dropFirst()))
        XCTAssertNil(summary.items[0])
        XCTAssertEqual(summary.items[1]?.id, rows[1].id)

        var traffic = ProcessTraffic()
        func read(_ multiplier: UInt64) -> [ProcessTraffic.Row] {
            let counts = Dictionary(uniqueKeysWithValues: rows.map { ($0.id.pid, ProcessTraffic.Bytes(received: UInt64($0.id.pid) * multiplier, sent: 0)) })
            return traffic.consume(counts, processes: rows, at: Double(multiplier)/1000, limit: 8, minimum: 4)
        }
        XCTAssertTrue(read(0).isEmpty)
        XCTAssertEqual(read(1000).map { $0.id.pid }, [10,9,8,7,6,5,4])
    }
}
