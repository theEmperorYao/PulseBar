import SwiftUI
import Darwin
import MonitorCore
import ProcessBridge

/// HotSpot PerfData v2, the local counter buffer used by jstat. Never attach an
/// agent or run binaries from a target's directory. Ignore all argument strings.
struct JVMReading: Sendable {
    let version, policy: String
    let heap, committed, metaspace, metaCommitted, threads, classes: UInt64?
    let young, full: UInt64?
    let youngSeconds, fullSeconds: Double?
    var heapRatio: Double? {
        guard let heap, let committed, committed > 0 else { return nil }
        return Double(heap) / Double(committed)
    }

    static func read(_ id: ProcessIdentity) -> Self? {
        guard id.uid == geteuid(), id.pid > 0 else { return nil }
        let folder = "hsperfdata_" + NSUserName()
        for root in [NSTemporaryDirectory(), "/tmp"] {
            let directory = URL(fileURLWithPath: root).appendingPathComponent(folder)
            let dir = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard dir >= 0 else { continue }
            defer { close(dir) }
            var st = stat()
            guard fstat(dir, &st) == 0, st.st_uid == id.uid, st.st_mode & 0o022 == 0 else { continue }
            let fd = openat(dir, String(id.pid), O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            guard fstat(fd, &st) == 0, st.st_uid == id.uid, st.st_mode & S_IFMT == S_IFREG,
                  st.st_size >= 32, st.st_size <= 1_048_576,
                  st.st_mtimespec.tv_sec >= Int(id.startTime / 1_000_000) else { continue }
            var bytes = [UInt8](repeating: 0, count: Int(st.st_size))
            let size = bytes.count
            guard Darwin.read(fd, &bytes, size) == size else { continue }
            var current = PBProcessInfo()
            guard pb_read_process(id.pid, &current) != 0, current.uid == id.uid,
                  current.start_time_us == id.startTime else { return nil }
            if let value = decode(bytes) { return value }
        }
        return nil
    }

    static func decode(_ bytes: [UInt8]) -> Self? {
        guard bytes.count >= 32, bytes.starts(with: [0xca, 0xfe, 0xc0, 0xc0, 1, 2]), bytes[7] == 1 else { return nil }
        func word(_ offset: Int) -> Int {
            bytes.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
        }
        let used = word(8), entries = word(28)
        var base = word(24)
        guard base >= 32, used <= bytes.count, base <= used, (1...8192).contains(entries) else { return nil }
        var numbers = [String: UInt64]()
        var strings = [String: String]()
        for _ in 0..<entries {
            guard base + 20 <= used else { return nil }
            let end = base + word(base), name = base + word(base + 4), value = base + word(base + 16)
            guard end > base, end <= used, name >= base + 20, name < end, value >= base + 20, value < end,
                  let zero = bytes[name..<end].firstIndex(of: 0), zero - name <= 512 else { return nil }
            let key = String(decoding: bytes[name..<zero], as: UTF8.self)
            if bytes[base + 12] == 74, word(base + 8) == 0, value + 8 <= end {
                let count = bytes.withUnsafeBytes { Int64(littleEndian: $0.loadUnaligned(fromByteOffset: value, as: Int64.self)) }
                if count >= 0 { numbers[key] = UInt64(count) }
            } else if bytes[base + 12] == 66, ["java.property.java.version", "sun.gc.policy.name", "sun.gc.collector.1.name"].contains(key) {
                strings[key] = String(decoding: bytes[value..<end].prefix(80).prefix { $0 != 0 }, as: UTF8.self)
            }
            base = end
        }
        guard let version = strings["java.property.java.version"] else { return nil }
        func sum(_ keys: [String]) -> UInt64? {
            guard !keys.isEmpty else { return nil }
            var total: UInt64 = 0
            for key in keys {
                guard let n = numbers[key], n <= UInt64.max - total else { return nil }
                total += n
            }
            return total
        }
        var spaces = [String](), generations = [String]()
        if let n = numbers["sun.gc.policy.generations"], (1...8).contains(n) {
            // JDK 8 still counts the legacy permanent generation in the policy
            // even though it exposes only young and old heap generations.
            let heapCount = version.hasPrefix("1.8.") && n == 3 ? 2 : n
            for i in 0..<heapCount {
                let prefix = "sun.gc.generation.\(i)."
                guard let count = numbers[prefix + "spaces"], (1...16).contains(count) else {
                    spaces.removeAll(); generations.removeAll(); break
                }
                generations.append(prefix + "capacity")
                for j in 0..<count { spaces.append(prefix + "space.\(j).used") }
            }
        }
        func seconds(_ index: Int) -> Double? {
            guard let frequency = numbers["sun.os.hrt.frequency"], frequency > 0,
                  let ticks = numbers["sun.gc.collector.\(index).time"] else { return nil }
            return Double(ticks) / Double(frequency)
        }
        let loaded = numbers["java.cls.loadedClasses"].flatMap { loaded -> UInt64? in
            guard let unloaded = numbers["java.cls.unloadedClasses"], unloaded <= loaded else { return nil }
            let shared = numbers["java.cls.sharedLoadedClasses"] ?? 0
            let released = numbers["java.cls.sharedUnloadedClasses"] ?? 0
            guard released <= shared else { return nil }
            return (loaded - unloaded) + (shared - released)
        }
        let policy = strings["sun.gc.policy.name"] ?? "—"
        let generational = ["GarbageFirst", "Copy:MSC", "ParScav:MSC", "ParScav:PSMarkSweep", "PSScavenge:PSParallelCompact"].contains(policy)
            || strings["sun.gc.collector.1.name"]?.localizedCaseInsensitiveContains("full") == true
        return Self(version: version, policy: policy, heap: sum(spaces), committed: sum(generations),
                    metaspace: numbers["sun.gc.metaspace.used"], metaCommitted: numbers["sun.gc.metaspace.capacity"],
                    threads: numbers["java.threads.live"], classes: loaded,
                    young: generational ? numbers["sun.gc.collector.0.invocations"] : nil,
                    full: generational ? numbers["sun.gc.collector.1.invocations"] : nil,
                    youngSeconds: generational ? seconds(0) : nil, fullSeconds: generational ? seconds(1) : nil)
    }
}

struct JVMWatch {
    var heapSince: Date?
    var counts: [(Date, UInt64)] = []
    var last: Date?
    mutating func alerts(ratio: Double?, full: UInt64?, now: Date) -> [String] {
        if let last, now.timeIntervalSince(last) > 8 { self = .init() }
        last = now
        var result = [String]()
        if let ratio, ratio > 0.85 {
            if let start = heapSince, now.timeIntervalSince(start) >= 60 {
                result.append("已提交堆使用率持续 1 分钟超过 85%")
                heapSince = now
            } else if heapSince == nil { heapSince = now }
        } else { heapSince = nil }
        counts.removeAll { now.timeIntervalSince($0.0) > 60 }
        if let full {
            if let previous = counts.first?.1, full >= previous, full - previous >= 3 {
                result.append("1 分钟内发生至少 3 次 Full GC")
                counts.removeAll()
            }
            counts.append((now, full))
        } else { counts.removeAll() }
        return result
    }
}

struct DeveloperJVMView: View {
    @ObservedObject var store: MonitorStore
    @State private var selection: ProcessIdentity?
    @State private var reading: JVMReading?
    @State private var history: [Double] = []
    @State private var waiting = true

    var body: some View {
        let candidates = store.processes.filter {
            $0.id.uid == geteuid() && ($0.name == "java" || $0.executablePath.hasSuffix("/bin/java"))
        }.sorted { $0.id.pid < $1.id.pid }
        let selected = candidates.first { $0.id == selection }
        VStack(alignment: .leading, spacing: 9) {
            DetailLabel(text: "本地 JVM · \(candidates.count)", trailing: "HotSpot PerfData · 只读")
            if candidates.isEmpty {
                Text("当前用户没有可见的 Java 进程").foregroundStyle(.secondary)
            } else {
                Picker("进程", selection: $selection) {
                    Text("选择 JVM 开始采样").tag(ProcessIdentity?.none)
                    ForEach(candidates) { item in
                        Text("\(item.name) · PID \(String(item.id.pid)) · \(Format.bytes(item.residentBytes))")
                            .tag(Optional(item.id))
                    }
                }.controlSize(.small)
                if let selected {
                    Text(selected.executablePath).lineLimit(1).truncationMode(.middle)
                        .font(.caption).foregroundStyle(.secondary).help(selected.executablePath)
                    KeyValueRow(label: "运行时间", value: Format.uptime(Date().timeIntervalSince1970 - Double(selected.id.startTime) / 1e6))
                    if let reading { metrics(reading) }
                    else {
                        Text(waiting ? "正在读取性能计数器…" : "未找到可读的 HotSpot PerfData。若 JVM 禁用了共享计数器，无法查看堆与 GC。")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                } else if selection != nil { Text("原进程已退出，请重新选择。") }
            }
        }.font(.system(size: 12))
        .task(id: selected?.id) {
            reading = nil
            history = []
            waiting = true
            guard let id = selected?.id else { return }
            var watch = JVMWatch()
            while !Task.isCancelled {
                let sample = await Task.detached(priority: .utility) { JVMReading.read(id) }.value
                guard !Task.isCancelled else { return }
                waiting = false
                reading = sample
                if let heap = sample?.heap { history = Array((history + [Double(heap)]).suffix(60)) }
                for alert in watch.alerts(ratio: sample?.heapRatio, full: sample?.full, now: Date()) {
                    DeveloperSignal.post(key: "jvm-\(id.pid)-\(id.startTime)-\(alert)", message: "JVM \(id.pid) · \(alert)")
                }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
    }

    private func gc(_ count: UInt64?, _ seconds: Double?) -> String {
        guard let count else { return "—" }
        return "\(count) 次 · " + (seconds.map { String(format: "%.3f s", $0) } ?? "—")
    }

    private func metrics(_ value: JVMReading) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            DetailLabel(text: "Java \(value.version)", trailing: value.policy)
            memory("堆", value.heap, value.committed, Palette.memory)
            memory("元空间", value.metaspace, value.metaCommitted, Palette.network)
            DetailLabel(text: "堆使用量", trailing: "每 3 秒 · 最近 60 点")
            Sparkline(values: history, color: Palette.memory, maximum: nil).frame(height: 55)
            KeyValueRow(label: "Young GC · 累计", value: gc(value.young, value.youngSeconds))
            KeyValueRow(label: "Full GC · 累计", value: gc(value.full, value.fullSeconds))
            KeyValueRow(label: "活动线程", value: value.threads.map(String.init) ?? "—")
            KeyValueRow(label: "已加载类", value: value.classes.map(String.init) ?? "—")
        }
    }

    private func memory(_ label: String, _ used: UInt64?, _ committed: UInt64?, _ color: Color) -> some View {
        VStack(spacing: 3) {
            KeyValueRow(label: label + " · 已用 / 已提交",
                        value: (used.map(Format.bytes) ?? "—") + " / " + (committed.map(Format.bytes) ?? "—"))
            if let used, let committed, committed > 0 {
                ProgressView(value: min(1, Double(used) / Double(committed))).tint(color)
            }
        }
    }
}
