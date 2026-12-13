import Foundation
import SQLite3

public struct TrafficTotals: Sendable, Equatable {
    public struct Bytes: Sendable, Equatable {
        public fileprivate(set) var received: UInt64 = 0
        public fileprivate(set) var sent: UInt64 = 0

        fileprivate mutating func add(_ other: Self) {
            received += min(other.received, .max - received)
            sent += min(other.sent, .max - sent)
        }
    }

    public fileprivate(set) var today = Bytes()
    public fileprivate(set) var week = Bytes()
    public fileprivate(set) var month = Bytes()
    public init() {}
}

/// Serial, alongside MetricHistory. Only local dates and byte counts go to disk.
/// Each interval belongs to the day of its ending sample, including a midnight crossing.
struct DailyTraffic {
    private typealias Bytes = TrafficTotals.Bytes
    private var previous = Bytes()
    private var totals = TrafficTotals()
    private var days: [Int: Bytes] = [:]
    private var dirty: Set<Int> = []
    private var period: DateInterval?
    private var activeCalendar: Calendar?
    private var day = 0
    private var cutoff: Int?

    mutating func load(_ db: OpaquePointer?) -> Bool {
        var query: OpaquePointer?
        let sql = "SELECT day,received,sent FROM daily_traffic ORDER BY day DESC LIMIT 40"
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(query) }
        while true {
            switch sqlite3_step(query) {
            case SQLITE_ROW:
                let key = Int(sqlite3_column_int64(query, 0))
                days[key] = Bytes(received: UInt64(bitPattern: sqlite3_column_int64(query, 1)),
                                  sent: UInt64(bitPattern: sqlite3_column_int64(query, 2)))
            case SQLITE_DONE: return true
            default: return false
            }
        }
    }

    private mutating func roll(to date: Date, calendar: Calendar) {
        // Calendar day labels stay stable when the user travels across time zones.
        var local = Calendar(identifier: .gregorian)
        local.timeZone = calendar.timeZone
        local.firstWeekday = calendar.firstWeekday
        func key(_ date: Date) -> Int {
            let c = local.dateComponents([.year, .month, .day], from: date)
            return (c.year ?? 0) * 10000 + (c.month ?? 0) * 100 + (c.day ?? 0)
        }
        activeCalendar = calendar
        period = local.dateInterval(of: .day, for: date)
        day = key(date)
        let week = key(local.dateInterval(of: .weekOfYear, for: date)?.start ?? date)
        let month = day / 100 * 100 + 1
        // Keep a few days beyond a full month for changes to zone or first weekday.
        let start = key(local.date(byAdding: .day, value: -34, to: date) ?? date)
        cutoff = start
        days = days.filter { $0.key >= start }
        dirty = dirty.filter { $0 >= start }
        totals = TrafficTotals()
        totals.today = days[day] ?? Bytes()
        for (key, bytes) in days where key <= day {
            if key >= week { totals.week.add(bytes) }
            if key >= month { totals.month.add(bytes) }
        }
    }

    mutating func consume(_ network: NetworkReading, at date: Date, calendar: Calendar = .current) -> TrafficTotals {
        let sameDay = period.map { date >= $0.start && date < $0.end } ?? false
        if !sameDay || activeCalendar != calendar {
            roll(to: date, calendar: calendar)
        }
        // NetworkReading is already normalized across interface changes and sleep.
        // It starts at zero for each app launch, unlike raw kernel counters.
        let current = Bytes(received: network.receivedBytes, sent: network.sentBytes)
        let delta = Bytes(received: current.received - min(current.received, previous.received),
                          sent: current.sent - min(current.sent, previous.sent))
        previous = current
        if delta.received > 0 || delta.sent > 0 {
            totals.today.add(delta)
            totals.week.add(delta)
            totals.month.add(delta)
            days[day] = totals.today
            dirty.insert(day)
        }
        return totals
    }

    // Only interpolates integers. Keep dirty rows until the enclosing transaction commits.
    func write(using execute: (String) -> Bool) -> Bool {
        if let cutoff, !execute("DELETE FROM daily_traffic WHERE day < \(cutoff)") { return false }
        for day in dirty {
            guard let bytes = days[day] else { continue }
            let received = Int64(bitPattern: bytes.received), sent = Int64(bitPattern: bytes.sent)
            guard execute("INSERT OR REPLACE INTO daily_traffic(day,received,sent) VALUES (\(day),\(received),\(sent))") else { return false }
        }
        return true
    }

    mutating func committed() {
        dirty.removeAll(keepingCapacity: true)
        cutoff = nil
    }
}
