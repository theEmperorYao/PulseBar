import Foundation
import SystemBridge

/// Owned by a single polling task. All requests use the same engine and HTTP connection.
actor DockerEngine {
    private let source: LocalDocker
    private var session: OpaquePointer?
    private var previous = [String: Sample.CPU]()
    private(set) var fallback = false

    init(_ source: LocalDocker) { self.source = source }
    deinit { if let session { pb_docker_close(session) } }

    private func read<T: Decodable>(_ type: T.Type, id: String? = nil) throws -> T {
        try Task.checkCancellation()
        if session == nil { session = pb_docker_open(source.socket) }
        var count = 0
        guard let session, let ptr = pb_docker_read(session, id, &count) else { throw LocalDocker.Failure.offline }
        return try JSONDecoder().decode(type, from: Data(bytes: ptr, count: count))
    }

    struct Summary: Decodable {
        struct Port: Decodable {
            let IP: String?
            let PrivatePort: Int
            let PublicPort: Int?
            let `Type`: String
            var text: String {
                let target = "\(PrivatePort)/\(Type)"
                guard let host = PublicPort else { return target }
                let ip = IP.map { $0.contains(":") ? "[\($0)]:" : $0 + ":" } ?? ""
                return "\(ip)\(host)→" + target
            }
        }
        struct ComposeLabels: Decodable {
            let project: String?
            enum CodingKeys: String, CodingKey { case project = "com.docker.compose.project" }
        }
        let Id, Image, State, Status: String
        let Names: [String]
        let Ports: [Port]?
        let Labels: ComposeLabels?
        func item() throws -> LocalDocker.Container {
            guard LocalDocker.validID(Id), let name = Names.first else { throw LocalDocker.Failure.invalid }
            return .init(ID: Id, Names: String(name.drop(while: { $0 == "/" })), Image: Image,
                         Ports: (Ports ?? []).map(\.text).sorted().joined(separator: ", "),
                         State: State, Status: Status, Project: Labels?.project ?? "")
        }
    }

    struct Sample: Decodable {
        struct CPU: Decodable {
            struct Usage: Decodable { let total_usage: UInt64? }
            let cpu_usage: Usage?
            let system_cpu_usage: UInt64?
            let online_cpus: Int?
            func percent(since old: CPU?) -> String {
                guard let old, let system = system_cpu_usage, let baseline = old.system_cpu_usage, system > baseline,
                      let total = cpu_usage?.total_usage, let start = old.cpu_usage?.total_usage, total >= start,
                      let count = online_cpus, count > 0 else { return "—" }
                return String(format: "%.2f%%", Double(total-start) / Double(system-baseline) * Double(count) * 100)
            }
        }
        struct Memory: Decodable {
            struct Cache: Decodable { let total_inactive_file, inactive_file: UInt64? }
            let usage, limit: UInt64?
            let stats: Cache?
            var used: UInt64? {
                guard let usage else { return nil }
                let cache = stats?.total_inactive_file ?? stats?.inactive_file ?? 0
                return cache < usage ? usage - cache : usage
            }
        }
        struct Network: Decodable { let rx_bytes, tx_bytes: UInt64? }
        struct Block: Decodable {
            struct IO: Decodable { let op: String; let value: UInt64 }
            let io_service_bytes_recursive: [IO]?
        }
        struct Tasks: Decodable { let current: UInt64? }
        let id: String
        let cpu_stats: CPU
        let memory_stats: Memory?
        let networks: [String:Network]?
        let blkio_stats: Block?
        let pids_stats: Tasks?

        func stats(since old: CPU?) -> LocalDocker.Stats {
            func bytes(_ n: UInt64) -> String {
                if n >= 1 << 30 { return String(format: "%.2fGiB", Double(n)/1073741824) }
                if n >= 1 << 20 { return String(format: "%.1fMiB", Double(n)/1048576) }
                if n >= 1024 { return String(format: "%.1fKiB", Double(n)/1024) }
                return "\(n)B"
            }
            func sum(_ values: [UInt64]) -> String {
                guard !values.isEmpty else { return "—" }
                var result: UInt64 = 0
                for v in values {
                    guard v <= UInt64.max - result else { return "—" }
                    result += v
                }
                return bytes(result)
            }
            let net = networks?.values
            let network = sum(net?.compactMap(\.rx_bytes) ?? []) + " / " + sum(net?.compactMap(\.tx_bytes) ?? [])
            let io = blkio_stats?.io_service_bytes_recursive ?? []
            let disk = ["read", "write"].map { op in sum(io.filter { $0.op.lowercased() == op }.map(\.value)) }.joined(separator: " / ")
            var memory = "—"
            if let used = memory_stats?.used, let limit = memory_stats?.limit, limit > 0 {
                memory = String(format: "%.2f%%", Double(used)/Double(limit)*100)
            }
            return .init(ID: id, CPUPerc: cpu_stats.percent(since: old), MemUsage: memory_stats?.used.map(bytes) ?? "—",
                         MemPerc: memory, NetIO: network, BlockIO: disk, PIDs: pids_stats?.current.map(String.init) ?? "—")
        }
    }

    func list() async throws -> [LocalDocker.Container] {
        if !fallback {
            do {
                let items = try read([Summary].self).map { try $0.item() }
                guard Set(items.map(\.id)).count == items.count else { throw LocalDocker.Failure.invalid }
                return items.sorted { $0.Names < $1.Names }
            } catch {
                try Task.checkCancellation()
                previous.removeAll()
                fallback = true
            }
        }
        return try await source.containers()
    }

    func samples(_ rows: [LocalDocker.Container]) async throws -> [String:LocalDocker.Stats] {
        let live = rows.filter(\.running)
        if live.isEmpty { previous.removeAll(); return [:] }
        if fallback { return try await source.statistics() }
        var next = [String:Sample.CPU]()
        var values = [String:LocalDocker.Stats]()
        let start = ContinuousClock.now
        for item in live {
            try Task.checkCancellation()
            guard let sample = try? read(Sample.self, id: item.id), sample.id == item.id else {
                if ContinuousClock.now - start > .seconds(3) { break }
                continue
            }
            values[item.id] = sample.stats(since: previous[item.id])
            next[item.id] = sample.cpu_stats
        }
        previous = next
        if values.isEmpty {
            try Task.checkCancellation()
            fallback = true
            return try await source.statistics()
        }
        return values
    }
}
