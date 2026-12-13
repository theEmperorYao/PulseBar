import XCTest
@testable import MonitorCore

final class MetricHistoryTests: XCTestCase {
    func testDemandLoadMergesUncommittedBucketsAndRetainsCurrentAverage() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.sqlite")
        do {
            let history = MetricHistory(url: url, now: Date(timeIntervalSince1970: 0), onDemand: true)
            _ = history.add(["cpu": 20], at: 0)
            _ = history.add(["cpu": 40], at: 1)
            _ = history.add(["cpu": 60], at: 6)
            XCTAssertEqual(history.select(.hour)[.hour].compactMap { $0["cpu"] }, [30, 60])
            XCTAssertEqual(history.select(.day)[.hour].count, 1)
            _ = history.add(["cpu": 100], at: 10)
            XCTAssertEqual(history.select(.hour)[.hour].compactMap { $0["cpu"] }, [30, 80])
            XCTAssertEqual(history.select(.live)[.live].count, 4)
        }
        let history = MetricHistory(url: url, now: Date(timeIntervalSince1970: 11), onDemand: true)
        _ = history.add(["cpu": 20], at: 11)
        XCTAssertEqual(history.select(.hour)[.hour].compactMap { $0["cpu"] }, [30, 60])
    }

    func testIntervalsAndMissingValues() {
        let history = MetricHistory()
        XCTAssertEqual(HistoryRange.allCases.map(\.step), [1, 6, 144, 1008, 4320])
        _ = history.add(["cpu": 10, "temperature": 50], at: 0)
        _ = history.add(["cpu": 30, "temperature": .nan], at: 1)
        let frame = history.add(["cpu": 0], at: 18)
        XCTAssertEqual(frame[.hour].map(\.time), [0, 18])
        XCTAssertEqual(frame[.hour][0]["cpu"], 20)
        XCTAssertEqual(frame[.hour][0]["temperature"], 50)
        XCTAssertNil(frame[.hour][1]["temperature"])
        XCTAssertEqual(frame[.hour][1]["cpu"], 0)
    }

    func testPersistenceAndExpiry() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.sqlite")
        do {
            let history = MetricHistory(url: url, now: Date(timeIntervalSince1970: 0))
            _ = history.add(["cpu": 20], at: 0)
            _ = history.add(["cpu": 40], at: 1)
            XCTAssertTrue(history.add(["cpu": 60], at: 6).saved)
        }
        let reopened = MetricHistory(url: url, now: Date(timeIntervalSince1970: 10))
        let frame = reopened.add(["cpu": 100], at: 10)
        XCTAssertTrue(frame.saved)
        XCTAssertEqual(frame[.live].count, 1)
        XCTAssertEqual(frame[.hour].compactMap { $0["cpu"] }, [30, 80])
        XCTAssertEqual(frame[.month].first?["cpu"], 55)
        let expired = reopened.add(["cpu": 75], at: 2592001)
        XCTAssertTrue(expired.saved)
        XCTAssertEqual(expired[.month].map(\.time), [2592000])
    }

    func testBoundedSeries() {
        for range in HistoryRange.allCases {
            let history = MetricHistory()
            for i in 0..<610 { _ = history.add(["x": Double(i)], at: i * range.step) }
            let series = history.add(["x": 610], at: 610 * range.step)[range]
            XCTAssertEqual(series.count, range == .live ? 60 : 600)
        }
    }
}
