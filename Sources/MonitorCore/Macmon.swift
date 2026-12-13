import Foundation
import SystemBridge

public struct MacmonReading: Codable, Sendable {
    public struct Tier: Codable, Sendable {
        public let label: String
        public let freq_mhz: Int
        public let active_ratio, scaled_ratio: Double
        public let cores: [Core]
    }
    public struct Core: Codable, Sendable {
        public let die_id, core_id, freq_mhz: Int
        public let active_ratio, scaled_ratio: Double
    }
    public let tiers: [Tier]
    public let gpuMHz: Int
    public let gpuActive, gpuScaled: Double
}

private struct Payload: Decodable {
    struct Client: Decodable {
        let pid: Int32
        let uid: UInt32
        let start: UInt64
        let percent, watts: Double
    }
    let clients: [Client]?
    let watts: [String: Double?]
    let reading: MacmonReading

    enum Keys: CodingKey { case clients, watts }
    init(from decoder: Decoder) throws {
        reading = try MacmonReading(from: decoder)
        let fields = try decoder.container(keyedBy: Keys.self)
        clients = try fields.decodeIfPresent([Client].self, forKey: .clients)
        watts = try fields.decode([String: Double?].self, forKey: .watts)
    }
}

public struct ProcessEnergy: Sendable {
    public let gpuPercent, watts: Double?
    public init(gpuPercent: Double?, watts: Double?) {
        self.gpuPercent = gpuPercent
        self.watts = watts
    }
}

/// The owner schedules all reads serially alongside the other system counters.
final class MacmonSampler {
    private let handle: OpaquePointer
    private var last: TimeInterval?
    private(set) var clients = [ProcessIdentity: ProcessEnergy]()
    init?() {
        guard let handle = pulse_macmon_create() else { return nil }
        self.handle = handle
    }
    deinit { pulse_macmon_destroy(handle) }

    func sample(collectClients: Bool) -> ChipMetrics? {
        clients.removeAll(keepingCapacity: true)
        let now = ProcessInfo.processInfo.systemUptime
        guard let raw = pulse_macmon_read(handle, collectClients) else { last = nil; return nil }
        defer { pulse_macmon_free(raw); last = now }
        guard let last, now > last, now - last < 10 else { return .empty }
        let data = Data(bytes: raw, count: strlen(raw))
        let decoder = JSONDecoder()
        guard let payload = try? decoder.decode(Payload.self, from: data) else { return nil }
        let reading = payload.reading
        var output = ChipMetrics.empty
        output.macmon = reading
        output.watts = payload.watts.compactMapValues { $0 }.filter { (0..<1000).contains($0.value) }
        for key in ["Chip", "System", "DRAM"] where output.watts[key] == 0 { output.watts[key] = nil }
        if reading.gpuActive > 0 && reading.gpuMHz > 0 { output.activeMHz["GPUPH"] = Double(reading.gpuMHz) }
        for tier in reading.tiers {
            for core in tier.cores {
                let name = "\(tier.label)CPU \(core.die_id).\(core.core_id)"
                output.frequencyChannels.append(name)
                if core.active_ratio > 0 && core.freq_mhz > 0 { output.activeMHz[name] = Double(core.freq_mhz) }
            }
        }
        for client in payload.clients ?? [] {
            let identity = ProcessIdentity(pid: client.pid, startTime: client.start, uid: client.uid)
            clients[identity] = ProcessEnergy(gpuPercent: client.percent, watts: client.watts)
        }
        return output
    }
}
