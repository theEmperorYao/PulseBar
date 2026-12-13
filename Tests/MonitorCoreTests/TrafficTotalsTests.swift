import XCTest
@testable import MonitorCore

final class TrafficTotalsTests: XCTestCase {
    private func reading(_ rx: UInt64, _ tx: UInt64) -> NetworkReading {
        NetworkReading(downloadBytesPerSecond: 999, uploadBytesPerSecond: 777,
                       receivedBytes: rx, sentBytes: tx, interfaceName: "en0", localAddress: "192.0.2.1")
    }

    func testLocalMidnightWeekAndMonthRollovers() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        calendar.firstWeekday = 2
        var book = DailyTraffic()
        let friday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2025, month: 1, day: 31, hour: 23, minute: 59, second: 59)))
        _ = book.consume(reading(100, 200), at: friday, calendar: calendar)
        let saturday = book.consume(reading(130, 220), at: friday.addingTimeInterval(1), calendar: calendar)
        XCTAssertEqual(saturday.today.received, 30)
        XCTAssertEqual(saturday.today.sent, 20)
        XCTAssertEqual(saturday.week.received, 130)
        XCTAssertEqual(saturday.month, saturday.today)
        let monday = book.consume(reading(140, 260), at: friday.addingTimeInterval(172801), calendar: calendar)
        XCTAssertEqual(monday.week, monday.today)
        XCTAssertEqual(monday.week.received, 10)
        XCTAssertEqual(monday.month.received, 40)
        XCTAssertEqual(monday.month.sent, 60)
    }

    func testEachCounterResetsIndependentlyAndTotalsSaturate() {
        var book = DailyTraffic()
        let date = Date(timeIntervalSince1970: 10_000)
        _ = book.consume(reading(100, 30), at: date)
        let reset = book.consume(reading(0, 40), at: date)
        XCTAssertEqual(reset.today.received, 100)
        XCTAssertEqual(reset.today.sent, 40)
        let after = book.consume(reading(.max, 0), at: date)
        XCTAssertEqual(after.today.received, .max)
        XCTAssertEqual(after.today.sent, 40)
    }

    func testBatchPersistenceAcrossRestartAndMidnight() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.sqlite")
        var local = Calendar(identifier: .gregorian)
        local.timeZone = .current
        let midnight = try XCTUnwrap(local.date(from: DateComponents(year: 2026, month: 6, day: 12)))
        func sample(_ history: MetricHistory, offset: Double, received: UInt64, sent: UInt64) -> HistoryFrame {
            let s = SystemSnapshot(timestamp: midnight.addingTimeInterval(offset), cpu: .empty, memory: .empty,
                                   network: reading(received, sent), disk: .empty, battery: nil)
            return history.sample(s, sensors: .empty, gpu: .empty)
        }
        do {
            let history = MetricHistory(url: url, now: midnight.addingTimeInterval(-2), onDemand: true)
            XCTAssertTrue(sample(history, offset: -2, received: 0, sent: 0).saved)
            _ = sample(history, offset: -1, received: 100, sent: 90)
            _ = sample(history, offset: 0, received: 130, sent: 95)
            XCTAssertEqual(history.select(.day).traffic.today.sent, 5)
            history.savePending()
            history.savePending()
        }
        let history = MetricHistory(url: url, now: midnight, onDemand: true)
        let first = sample(history, offset: 1, received: 0, sent: 0)
        XCTAssertTrue(first.saved)
        XCTAssertEqual(first.traffic.today.received, 30)
        XCTAssertEqual(first.traffic.month.received, 130)
        let next = sample(history, offset: 2, received: 20, sent: 30)
        XCTAssertEqual(next.traffic.today.sent, 35)
        XCTAssertEqual(next.traffic.month.received, 150)
        XCTAssertEqual(next.traffic.month.sent, 125)
    }
}
