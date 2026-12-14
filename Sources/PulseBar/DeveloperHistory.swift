import Foundation
import MonitorCore
import SQLite3

struct RecordedProcess: Identifiable, Codable, Sendable {
    let id: ProcessIdentity
    let name: String
    let cpu: Double
    let bytes: UInt64
    init(_ p: ProcessReading) {
        id = p.id
        name = p.name
        cpu = p.cpuPercent
        bytes = p.residentBytes
    }
}

struct DevPoint: Codable, Sendable, Identifiable {
    let time: Int
    let cpu: Double
    let memory: Double
    let io: Double?
    let leaders: [RecordedProcess]
    let favorite: [String: RecordedProcess]
    var id: Int { time }
}

struct DeveloperEvent: Codable, Identifiable, Sendable {
    let id: UUID
    let time: Int
    let message: String
}

struct DeveloperFeed: Sendable {
    var alerts: [DeveloperEvent] = []
    var error: String?
}

enum DeveloperSignal {
    static let notification = Notification.Name("PulseBar.developer.signal")
    static func post(key: String, message: String) {
        NotificationCenter.default.post(name: notification, object: nil, userInfo: ["key": key, "message": message])
    }
}

enum DevPref {
    static let recording = "PulseBar.dev.record"
    static let cpu = "PulseBar.dev.cpu"
    static let memory = "PulseBar.dev.memory"
    static let threads = "PulseBar.dev.threads"
    static let disk = "PulseBar.dev.disk"
}

/// SQLite is accessed only on the shared serial sampling queue. This database is
/// separate from anonymous system history so that a purge never touches system charts.
final class DeveloperArchive {
    private var db: OpaquePointer?
    private(set) var failed = false
    init(url: URL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path) {
                guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                    failed = true
                    return
                }
            }
        } catch { failed = true; return }
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { failed = true; return }
        execute("PRAGMA secure_delete=ON; PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; CREATE TABLE IF NOT EXISTS samples(kind INTEGER,t INTEGER,payload BLOB); CREATE INDEX IF NOT EXISTS byTime ON samples(kind,t)")
    }
    deinit { sqlite3_close(db) }
    private func execute(_ sql: String) {
        if db == nil || sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK { failed = true }
    }
    func insert<T: Encodable>(_ item: T, kind: Int, time: Int) {
        var stmt: OpaquePointer?
        guard db != nil, let data = try? JSONEncoder().encode(item),
              sqlite3_prepare_v2(db, "INSERT INTO samples VALUES(?,?,?)", -1, &stmt, nil) == SQLITE_OK else { failed = true; return }
        sqlite3_bind_int(stmt, 1, Int32(kind))
        sqlite3_bind_int64(stmt, 2, Int64(time))
        data.withUnsafeBytes { buffer in
            defer { sqlite3_finalize(stmt) }
            if sqlite3_bind_blob(stmt, 3, buffer.baseAddress, Int32(buffer.count), nil) != SQLITE_OK ||
               sqlite3_step(stmt) != SQLITE_DONE { failed = true }
        }
    }
    func read<T: Decodable>(_ type: T.Type, kind: Int, since: Int, through: Int) -> [T] {
        var stmt: OpaquePointer?
        guard db != nil, sqlite3_prepare_v2(db, "SELECT payload FROM samples WHERE kind=? AND t>=? AND t<=? ORDER BY t", -1, &stmt, nil) == SQLITE_OK else { failed = true; return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(kind))
        sqlite3_bind_int64(stmt, 2, Int64(since))
        sqlite3_bind_int64(stmt, 3, Int64(through))
        var rows = [T]()
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let bytes = sqlite3_column_blob(stmt, 0) else { continue }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
            if let record = try? JSONDecoder().decode(type, from: data) { rows.append(record) }
        }
        return rows
    }
    func prune(_ now: Int) {
        for (kind, seconds) in [(5,3600),(60,86400),(30,86400),(0,604800)] {
            execute("DELETE FROM samples WHERE kind=\(kind) AND (t<\(now-seconds) OR t>\(now))")
        }
    }
    func clear() { execute("DELETE FROM samples; PRAGMA wal_checkpoint(TRUNCATE)") }
}

final class DeveloperRecorder {
    private struct Baseline {
        var busySince: Int?
        var memory: [(Int, UInt64, Int32?)] = []
    }
    private var baseline = [ProcessIdentity: Baseline]()
    private var seen = [String: Int]()
    private var ports = Set<String>()
    private var previous = Set<String>()
    private var owners: [String: ProcessIdentity] = [:]
    private var last = [Int: Int]()
    private var lastCheck: Int?
    private(set) var archive: DeveloperArchive?
    private(set) var feed = DeveloperFeed()
    private let defaults: UserDefaults
    private let url: URL?
    init(url: URL?, defaults: UserDefaults = .standard) {
        self.url = url
        self.defaults = defaults
    }
    private var mode = DeveloperMode()
    var needsProcesses: Bool { mode.includes(.alerts) || enabled }
    private var enabled: Bool { mode.includes(.history) && url != nil && defaults.bool(forKey: DevPref.recording) }

    func configure(_ mode: DeveloperMode) {
        guard mode != self.mode else { return }
        if mode.includes(.alerts) != self.mode.includes(.alerts) {
            baseline.removeAll()
            seen.removeAll()
        }
        if mode.includes(.listeners) != self.mode.includes(.listeners) ||
            mode.includes(.alerts) != self.mode.includes(.alerts) {
            ports.removeAll()
            previous.removeAll()
            owners.removeAll()
            last[15] = nil
        }
        if !mode.includes(.history) { archive = nil }
        self.mode = mode
    }
    private func setting(_ name: String, _ fallback: Int) -> Int {
        let value = defaults.integer(forKey: name)
        return value > 0 ? value : fallback
    }
    func event(_ key: String, _ message: String, time: Int) {
        guard mode.includes(.alerts) else { return }
        if key.hasPrefix("docker."), !mode.includes(.docker) { return }
        if key.hasPrefix("jvm-"), !mode.includes(.jvm) { return }
        if let then = seen[key], time >= then, time - then < 600 { return }
        seen[key] = time
        let item = DeveloperEvent(id: UUID(), time: time, message: message)
        feed.alerts.insert(item, at: 0)
        if feed.alerts.count > 300 { feed.alerts.removeLast() }
        if enabled { archive?.insert(item, kind: 0, time: time) }
    }
    func prepare(now: Int) {
        guard mode.includes(.history), archive == nil, let url, enabled || FileManager.default.fileExists(atPath: url.path) else { return }
        let file = DeveloperArchive(url: url)
        archive = file
        file.prune(now)
        feed.alerts = Array(file.read(DeveloperEvent.self, kind: 0, since: now-604800, through: now).suffix(300).reversed())
    }
    func clear() {
        archive?.clear()
        baseline.removeAll()
        seen.removeAll()
        feed = DeveloperFeed()
        if archive?.failed == true { feed.error = "无法确认清除结果，请检查本地数据库。" }
    }

    private func due(_ interval: Int, _ time: Int) -> Bool {
        if let then = last[interval], then <= time, time - then < interval { return false }
        last[interval] = time
        return true
    }
    func observe(_ all: [ProcessReading], value: SystemSnapshot, time: Int) {
        prepare(now: time)
        guard (mode.includes(.alerts) || enabled), due(5, time) else { return }
        if let then = lastCheck, time - then > 12 || time < then {
            baseline.removeAll()
            previous.removeAll()
            ports.removeAll()
        }
        lastCheck = time
        let mine = all.filter { $0.id.uid == geteuid() && $0.hasResourceAccess }
        let minute = due(60, time)
        if minute { archive?.prune(time) }
        if mode.includes(.alerts) { detectAnomalies(mine, value: value, time: time, minute: minute) }
        let favorites = mode.includes(.listeners) ? Set(defaults.stringArray(forKey: DeveloperServices.favoritesKey) ?? []) : []
        if due(15, time) {
            owners.removeAll()
            if !favorites.isEmpty {
                for p in mine {
                    for binding in DeveloperServices.bindings(p) where favorites.contains(binding.key) { owners[binding.key] = p.id }
                }
                let live = Set(owners.keys)
                for key in previous.subtracting(ports).subtracting(live).intersection(favorites) {
                    event("port"+key, key + "  连续两次未发现本地服务", time: time)
                }
                previous = ports
                ports = live
            } else { ports.removeAll(); previous.removeAll() }
        }
        guard enabled, let archive else { return }
        let rates = value.storage.drives.compactMap(\.rates)
        let io = rates.isEmpty ? nil : rates.reduce(0.0) { $0 + $1.readBytes + $1.writtenBytes }
        let point = DevPoint(time: time, cpu: value.cpu.usage, memory: Double(value.memory.used)/Double(max(1,value.memory.total))*100, io: io,
                             leaders: mine.prefix(10).map(RecordedProcess.init), favorite: [:])
        archive.insert(point, kind: 5, time: time)
        if minute { archive.insert(point, kind: 60, time: time) }
        if due(30, time), !favorites.isEmpty {
            let items = owners.filter { favorites.contains($0.key) }.compactMapValues { id in mine.first { $0.id == id }.map(RecordedProcess.init) }
            archive.insert(DevPoint(time: time, cpu: point.cpu, memory: point.memory, io: io, leaders: [], favorite: items), kind: 30, time: time)
        }
        if archive.failed { feed.error = "进程历史写入失败" }
    }

    private func detectAnomalies(_ mine: [ProcessReading], value: SystemSnapshot, time: Int, minute: Bool) {
        let cpuLimit = Double(setting(DevPref.cpu, 80)) / Double(max(1, ProcessInfo.processInfo.activeProcessorCount))
        let memoryLimit = UInt64(min(100000, setting(DevPref.memory, 500))) * 1048576
        let threadLimit = setting(DevPref.threads, 100)
        if minute {
            feed.alerts.removeAll { time - $0.time > 604800 }
            seen = seen.filter { time - $0.value < 600 }
            let disk = value.disk
            if disk.total > 0, Double(disk.available)/Double(disk.total) * 100 < Double(setting(DevPref.disk, 10)) {
                event("disk", "磁盘可用空间仅剩 " + Format.bytes(disk.available), time: time)
            }
        }
        var next = [ProcessIdentity: Baseline]()
        for p in mine {
            var state = baseline[p.id] ?? Baseline()
            let key = "\(p.id.pid)-\(p.id.startTime)"
            let name = "\(p.name) · \(p.id.pid)"
            if p.cpuPercent >= cpuLimit {
                state.busySince = state.busySince ?? time
                if time - (state.busySince ?? time) >= 60 {
                    event("cpu"+key, name + "  CPU 持续偏高 1 分钟", time: time)
                }
            } else { state.busySince = nil }
            if minute {
                state.memory.append((time, p.residentBytes, p.threads))
                if state.memory.count > 11 { state.memory.removeFirst() }
                if let first = state.memory.first, time - first.0 >= 600 {
                    if p.residentBytes > first.1, p.residentBytes - first.1 >= memoryLimit,
                       zip(state.memory, state.memory.dropFirst()).filter({ $1.1 > $0.1 }).count >= 8 {
                        event("mem"+key, name + "  内存持续增长 +" + Format.bytes(p.residentBytes - first.1), time: time)
                    }
                    if let before = first.2, let threads = p.threads, Int(threads) - Int(before) >= threadLimit {
                        event("threads"+key, name + "  线程增加 \(threads-before)", time: time)
                    }
                }
            }
            next[p.id] = state
        }
        baseline = next
    }
}
