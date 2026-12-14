import Foundation
import SQLite3

public enum HistoryRange: Int, CaseIterable, Sendable {
    case live = 60, hour = 3600, day = 86400, week = 604800, month = 2592000
    public var step: Int { self == .live ? 1 : rawValue / 600 }
    public var title: String {
        switch self {
        case .live: return "1 分钟"
        case .hour: return "1 小时"
        case .day: return "24 小时"
        case .week: return "7 天"
        case .month: return "30 天"
        }
    }
}

public struct HistoryBucket: Codable, Sendable {
    public let time: Int
    private struct Aggregate: Codable, Sendable {
        var total = 0.0
        var count = 0
    }
    private var metrics: [String: Aggregate] = [:]
    init(time: Int) { self.time = time }
    public subscript(key: String) -> Double? {
        guard let item = metrics[key], item.count > 0 else { return nil }
        return item.total / Double(item.count)
    }
    mutating func add(_ readings: [String: Double]) {
        for (key, value) in readings where value.isFinite {
            metrics[key, default: Aggregate()].total += value
            metrics[key, default: Aggregate()].count += 1
        }
    }
}

public struct HistoryFrame: Sendable {
    fileprivate var series: [HistoryRange: [HistoryBucket]] = [:]
    public fileprivate(set) var saved = true
    public fileprivate(set) var traffic = TrafficTotals()
    public init() {}
    public subscript(range: HistoryRange) -> [HistoryBucket] { series[range] ?? [] }
}

/// Confined to the sampling queue. Never persist process names, paths, IP addresses or SSIDs.
public final class MetricHistory {
    private var frame = HistoryFrame()
    private var traffic = DailyTraffic()
    private var db: OpaquePointer?
    private var lastWrite: Int?
    private var pending: [HistoryRange: [Int: HistoryBucket]] = [:]
    private let persistent: Bool
    public static var localURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PulseBar/history.sqlite")
    }
    private var selected: HistoryRange?
    public init(url: URL? = nil, now: Date = Date(), onDemand: Bool = false) {
        persistent = url != nil
        guard let url else { return }
        frame.saved = false
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { return }
        guard sqlite3_open(url.path, &db) == SQLITE_OK,
              execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; CREATE TABLE IF NOT EXISTS history(r INTEGER,t INTEGER,data BLOB,PRIMARY KEY(r,t)) WITHOUT ROWID;"),
              execute("CREATE TABLE IF NOT EXISTS daily_traffic(day INTEGER PRIMARY KEY,received INTEGER NOT NULL,sent INTEGER NOT NULL)"),
              traffic.load(db) else { return }
        if onDemand { selected = .live }
        let end = Int(now.timeIntervalSince1970)
        for range in HistoryRange.allCases where range != .live {
            let start = onDemand ? end / range.step * range.step : Self.start(range, end)
            var statement: OpaquePointer?
            let sql = "SELECT data FROM history WHERE r=\(range.rawValue) AND t BETWEEN \(start) AND \(end) ORDER BY t"
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(statement) }
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let bytes = sqlite3_column_blob(statement, 0) else { continue }
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
                if let bucket = try? JSONDecoder().decode(HistoryBucket.self, from: data) {
                    frame.series[range, default: []].append(bucket)
                }
            }
        }
        frame.saved = true
    }
    // In on-demand mode the other persisted ranges only need their active aggregate.
    public func select(_ range: HistoryRange) -> HistoryFrame {
        guard let old = selected, old != range, let end = lastSample else { return frame }
        if range != .live {
            let start = Self.start(range, end)
            var statement: OpaquePointer?
            let sql = "SELECT data FROM history WHERE r=\(range.rawValue) AND t BETWEEN \(start) AND \(end) ORDER BY t"
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return frame }
            defer { sqlite3_finalize(statement) }
            var merged = pending[range] ?? [:]
            let decoder = JSONDecoder()
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let bytes = sqlite3_column_blob(statement, 0) else { continue }
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
                if let item = try? decoder.decode(HistoryBucket.self, from: data), merged[item.time] == nil {
                    merged[item.time] = item
                }
            }
            frame.series[range] = merged.values.filter { (start...end).contains($0.time) }.sorted { $0.time < $1.time }
        }
        if old != .live { frame.series[old] = Array(frame[old].suffix(1)) }
        selected = range
        return frame
    }

    private var lastSample: Int?
    public func savePending() {
        if let lastSample, !pending.isEmpty { frame.saved = flush(lastSample) }
    }
    deinit { savePending(); sqlite3_close(db) }
    private func execute(_ sql: String) -> Bool {
        sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }
    private static func start(_ range: HistoryRange, _ time: Int) -> Int {
        time / range.step * range.step - range.rawValue + range.step
    }
    func add(_ values: [String: Double], at time: Int) -> HistoryFrame {
        for range in HistoryRange.allCases {
            let t = time / range.step * range.step
            let start = Self.start(range, time)
            var rows = frame.series.removeValue(forKey: range) ?? []
            if let last = rows.last, last.time > t { rows.removeAll { $0.time > t } }
            if rows.last?.time != t {
                if let selected, range != .live && range != selected { rows.removeAll(keepingCapacity: true) }
                else if let first = rows.first, first.time < start { rows.removeAll { $0.time < start } }
                rows.append(HistoryBucket(time: t))
            }
            rows[rows.count - 1].add(values)
            frame.series[range] = rows
            if persistent && range != .live {
                if pending[range, default: [:]].count >= 600 {
                    pending[range] = pending[range]?.filter { $0.key >= start && $0.key <= t }
                }
                pending[range, default: [:]][t] = rows.last
            }
        }
        lastSample = time
        if persistent && (lastWrite == nil || abs(time - (lastWrite ?? time)) >= 18) {
            lastWrite = time
            frame.saved = flush(time)
        }
        return frame
    }
    private func flush(_ time: Int) -> Bool {
        guard db != nil, execute("BEGIN IMMEDIATE") else { return false }
        defer { if sqlite3_get_autocommit(db) == 0 { _ = execute("ROLLBACK") } }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO history VALUES (?,?,?)", -1, &statement, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(statement) }
        for range in HistoryRange.allCases where range != .live {
            let start = Self.start(range, time)
            guard execute("DELETE FROM history WHERE r=\(range.rawValue) AND (t<\(start) OR t>\(time))") else { return false }
            for (t, item) in pending[range] ?? [:] where t >= start && t <= time {
                guard let data = try? JSONEncoder().encode(item) else { return false }
                sqlite3_bind_int64(statement, 1, Int64(range.rawValue))
                sqlite3_bind_int64(statement, 2, Int64(t))
                let success = data.withUnsafeBytes { buffer in
                    defer { sqlite3_reset(statement); sqlite3_clear_bindings(statement) }
                    return sqlite3_bind_blob(statement, 3, buffer.baseAddress, Int32(buffer.count), nil) == SQLITE_OK &&
                        sqlite3_step(statement) == SQLITE_DONE
                }
                guard success else { return false }
            }
        }
        guard traffic.write(using: execute), execute("COMMIT") else { return false }
        traffic.committed()
        pending.removeAll()
        return true
    }

    public func sample(_ s: SystemSnapshot, sensors: SensorReading, gpu: GPUReading) -> HistoryFrame {
        frame.traffic = traffic.consume(s.network, at: s.timestamp)
        let gb = 1_073_741_824.0
        var values = ["cpu": s.cpu.usage, "system": s.cpu.system, "user": s.cpu.user]
        if s.cpu.cores.isEmpty { values.removeAll() }
        for core in s.cpu.cores { values["core.\(core.id)"] = core.usage }
        for (index, load) in s.cpu.loadAverage.enumerated() { values["load.\(index)"] = load }
        if s.memory.total > 0 {
            values["memory"] = Double(s.memory.used) / gb
            values["wired"] = Double(s.memory.wired) / gb
            values["compressed"] = Double(s.memory.compressed) / gb
            values["swap"] = Double(s.memory.swapUsed) / gb
        }
        if s.network.interfaceName != "未连接" {
            values["down"] = s.network.downloadBytesPerSecond
            values["up"] = s.network.uploadBytesPerSecond
        }
        if s.disk.total > 0 { values["disk"] = Double(s.disk.available) / gb }
        for volume in s.storage.volumes {
            guard let key = volume.historyKey else { continue }
            if key != "disk" { values[key] = Double(volume.available) / gb }
            guard let physicalID = volume.physicalID,
                  let rates = s.storage.drives.first(where: { $0.id == physicalID })?.rates else { continue }
            // Same device may back several volumes. These are explicitly whole-drive
            // readings; do not sum them to build the cross-device totals below.
            values[key + ".read"] = rates.readBytes
            values[key + ".write"] = rates.writtenBytes
            values[key + ".reads"] = rates.reads
            values[key + ".writes"] = rates.writes
        }
        let rates = s.storage.drives.compactMap(\.rates)
        if !rates.isEmpty {
            values["read"] = rates.reduce(0) { $0 + $1.readBytes }
            values["write"] = rates.reduce(0) { $0 + $1.writtenBytes }
            values["reads"] = rates.reduce(0) { $0 + $1.reads }
            values["writes"] = rates.reduce(0) { $0 + $1.writes }
        }
        for (key, watts) in s.chip.watts { values["watts." + key] = watts }
        if let metrics = s.chip.macmon {
            for tier in metrics.tiers {
                values["active." + tier.label] = tier.active_ratio * 100
                values["scaled." + tier.label] = tier.scaled_ratio * 100
                if tier.active_ratio > 0 { values["freq." + tier.label] = Double(tier.freq_mhz) }
            }
            values["active.GPU"] = metrics.gpuActive * 100
            values["scaled.GPU"] = metrics.gpuScaled * 100
        }
        values["gpu"] = gpu.utilization
        values["gpuMemory"] = gpu.deviceMemoryBytes.map { Double($0) / gb }
        values["battery"] = s.battery?.percent
        values["power"] = s.power.systemWatts
        values["health"] = s.power.nominalPercent
        values["cycles"] = s.power.cycles.map(Double.init)
        values["temperature"] = sensors.cpuTemperature
        for item in sensors.temperatures + sensors.fans + sensors.electrical { values["sensor." + item.id] = item.value }
        return add(values, at: Int(s.timestamp.timeIntervalSince1970))
    }
}
