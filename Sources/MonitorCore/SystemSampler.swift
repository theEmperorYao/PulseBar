import Darwin
import Foundation
import SystemBridge

// Internal arithmetic is independent of the OS for deterministic edge-case tests.
struct CPUTickCounter {
    var user: UInt32
    var system: UInt32
    var idle: UInt32
    var nice: UInt32
}

struct CPUCounterDelta {
    var previous: [CPUTickCounter] = []

    mutating func consume(_ current: [CPUTickCounter]) -> (usage: Double, user: Double, system: Double, cores: [Double]) {
        defer { previous = current }
        guard previous.count == current.count, !current.isEmpty else {
            return (0, 0, 0, Array(repeating: 0, count: current.count))
        }
        var user: UInt64 = 0, system: UInt64 = 0, total: UInt64 = 0
        let cores = zip(current, previous).map { now, old -> Double in
            // Mach CPU load counters are unsigned 32-bit and legitimately wrap.
            let u = UInt64(now.user &- old.user) + UInt64(now.nice &- old.nice)
            let s = UInt64(now.system &- old.system)
            let idle = UInt64(now.idle &- old.idle)
            let sum = u + s + idle
            user += u; system += s; total += sum
            return sum == 0 ? 0 : Double(u + s) / Double(sum) * 100
        }
        guard total > 0 else { return (0, 0, 0, cores) }
        return (Double(user + system) / Double(total) * 100,
                Double(user) / Double(total) * 100,
                Double(system) / Double(total) * 100, cores)
    }
}

struct NetworkCounterSample {
    let interface: String
    let address: String
    let received: UInt64
    let sent: UInt64
}

struct NetworkCounterDelta {
    var previous: NetworkCounterSample?
    var previousTime: TimeInterval?
    var receivedTotal: UInt64 = 0
    var sentTotal: UInt64 = 0

    mutating func consume(_ current: NetworkCounterSample?, at time: TimeInterval) -> NetworkReading {
        defer { previous = current; previousTime = time }
        guard let current else {
            return NetworkReading(downloadBytesPerSecond: 0, uploadBytesPerSecond: 0, receivedBytes: receivedTotal, sentBytes: sentTotal, interfaceName: "未连接", localAddress: "—")
        }
        let address = current.address.isEmpty ? "—" : current.address
        guard let old = previous, old.interface == current.interface, let oldTime = previousTime,
              time.isFinite, oldTime.isFinite, time > oldTime else {
            return NetworkReading(downloadBytesPerSecond: 0, uploadBytesPerSecond: 0, receivedBytes: receivedTotal, sentBytes: sentTotal, interfaceName: current.interface, localAddress: address)
        }
        // A reconnect, interface switch or kernel counter reset must never generate a burst.
        let received = current.received >= old.received ? current.received - old.received : 0
        let sent = current.sent >= old.sent ? current.sent - old.sent : 0
        receivedTotal = saturatingAdd(receivedTotal, received)
        sentTotal = saturatingAdd(sentTotal, sent)
        let duration = time - oldTime
        let downloadRate = Double(received) / duration
        let uploadRate = Double(sent) / duration
        return NetworkReading(downloadBytesPerSecond: downloadRate.isFinite ? downloadRate : 0,
                              uploadBytesPerSecond: uploadRate.isFinite ? uploadRate : 0,
                              receivedBytes: receivedTotal, sentBytes: sentTotal,
                              interfaceName: current.interface, localAddress: address)
    }

    private func saturatingAdd(_ left: UInt64, _ right: UInt64) -> UInt64 {
        let sum = left.addingReportingOverflow(right)
        return sum.overflow ? .max : sum.partialValue
    }
}

/// Stateful reader. Call serially on a background queue; UI and all panels share one instance.
public final class SystemSampler {
    private var storage = StorageSampler()
    private var links = LinkSampler()
    private let power = PowerSampler()
    private var cachedPower = PowerMetrics.empty
    private lazy var chip = ChipSampler()
    private lazy var macmon = MacmonSampler()
    public var gpuClients: [ProcessIdentity: ProcessEnergy] { macmon?.clients ?? [:] }
    private var cpuDelta = CPUCounterDelta()
    private var networkDelta = NetworkCounterDelta()
    private let performanceCount: Int
    private let efficiencyCount: Int
    private var cachedDisk: DiskReading = .empty
    private var cachedBattery: BatteryReading?
    private var lastSlowSample: TimeInterval = -.infinity

    public init() {
        let levels = Int(pb_sysctl_int("hw.nperflevels"))
        var performance = 0, efficiency = 0
        for level in 0..<max(0, min(levels, 16)) {
            let name = Self.sysctlString("hw.perflevel\(level).name").lowercased()
            let count = Int(pb_sysctl_int("hw.perflevel\(level).logicalcpu"))
            if name.contains("performance") { performance += count }
            if name.contains("efficiency") { efficiency += count }
        }
        performanceCount = performance
        efficiencyCount = efficiency
    }

    public func resetDeltas() {
        storage = StorageSampler()
        links = LinkSampler()
        networkDelta.previous = nil
        networkDelta.previousTime = nil
        cpuDelta = CPUCounterDelta()
        route = PBNetworkStats()
        lastSlowSample = -.infinity
        chip = ChipSampler()
        macmon = MacmonSampler()
    }

    private var cachedMemory: MemoryReading?
    private var cachedChip = ChipMetrics.empty
    private var cachedLinks = LinkMetrics.empty
    public func sample(memory: Bool = true, hardware: Bool = true, clients: Bool = true,
                       interfaces: Bool = true, networkVisible: Bool = true, diskVisible: Bool = true) -> SystemSnapshot {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastSlowSample >= 10 {
            cachedDisk = readDisk()
            cachedBattery = readBattery()
            cachedPower = power.sample()
            lastSlowSample = now
        }
        if memory || cachedMemory == nil { cachedMemory = readMemory() }
        var snapshot = SystemSnapshot(timestamp: Date(), cpu: readCPU(), memory: cachedMemory ?? .empty,
                              network: readNetwork(at: now, refreshRoute: interfaces), disk: cachedDisk, battery: cachedBattery)
        snapshot.storage = storage.sample(refreshVolumes: diskVisible)
        if interfaces { cachedLinks = links.sample(wifiInterval: networkVisible ? 5 : 30) }
        snapshot.links = cachedLinks
        snapshot.power = cachedPower
        if hardware {
            cachedChip = macmon?.sample(collectClients: clients) ?? chip?.sample(at: now) ?? .empty
        }
        snapshot.chip = cachedChip
        return snapshot
    }

    private func readCPU() -> CPUReading {
        let capacity = max(1, min(ProcessInfo.processInfo.processorCount, 1024))
        var raw = Array(repeating: PBCPUTicks(), count: capacity)
        let count = raw.withUnsafeMutableBufferPointer { buffer in pb_read_cpu_ticks(buffer.baseAddress, buffer.count) }
        let counters = raw.prefix(count).map { CPUTickCounter(user: $0.user, system: $0.system, idle: $0.idle, nice: $0.nice) }
        let delta = cpuDelta.consume(counters)
        // perflevel counts do NOT provide a supported mapping to Mach logical CPU indices.
        // Preserve real logical indices and report unknown kind rather than guess P/E ordering.
        let cores = delta.cores.enumerated().map { CoreReading(id: $0.offset, kind: .unknown, usage: $0.element) }
        var loads = [Double](repeating: 0, count: 3)
        let loaded = getloadavg(&loads, 3)
        if loaded < 3 { loads = Array(loads.prefix(max(0, Int(loaded)))) }
        return CPUReading(usage: delta.usage, user: delta.user, system: delta.system, cores: cores,
                          loadAverage: loads, uptime: ProcessInfo.processInfo.systemUptime,
                          performanceCoreCount: performanceCount, efficiencyCoreCount: efficiencyCount)
    }

    private func readMemory() -> MemoryReading {
        var raw = PBMemoryStats()
        guard pb_read_memory(&raw) else { return .empty }
        let pressure: String
        switch raw.pressure_level {
        case 1: pressure = "低"
        case 2: pressure = "偏高"
        case 4: pressure = "高"
        default: pressure = "未知"
        }
        var result = MemoryReading(total: raw.total, used: raw.used, wired: raw.wired,
                             compressed: raw.compressed, cached: raw.cached,
                             swapUsed: raw.swap_used, pressure: pressure)
        result.details = VMDetails(app: raw.app, active: raw.active, inactive: raw.inactive, free: raw.free_bytes,
                                   speculative: raw.speculative, purgeable: raw.purgeable,
                                   swapTotal: raw.has_swap ? raw.swap_total : nil,
                                   pageins: raw.pageins, pageouts: raw.pageouts, swapins: raw.swapins,
                                   swapouts: raw.swapouts, compressions: raw.compressions, decompressions: raw.decompressions)
        return result
    }

    private var route = PBNetworkStats()
    private func readNetwork(at time: TimeInterval, refreshRoute: Bool) -> NetworkReading {
        var raw = route
        guard (!refreshRoute && pb_refresh_network(&raw)) || pb_read_network(&raw) else { return networkDelta.consume(nil, at: time) }
        route = raw
        let name = withUnsafePointer(to: &raw.interface_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: 32) { String(cString: $0) }
        }
        let address = withUnsafePointer(to: &raw.local_address) {
            $0.withMemoryRebound(to: CChar.self, capacity: 64) { String(cString: $0) }
        }
        return networkDelta.consume(NetworkCounterSample(interface: name, address: address, received: raw.received, sent: raw.sent), at: time)
    }

    private func readDisk() -> DiskReading {
        // The writable data volume shares APFS container space with the boot volume.
        let url = URL(fileURLWithPath: NSHomeDirectory())
        guard let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]) else { return .empty }
        let total = UInt64(max(0, values.volumeTotalCapacity ?? 0))
        let available = UInt64(max(0, values.volumeAvailableCapacity ?? 0))
        return DiskReading(total: total, available: min(total, available))
    }

    private func readBattery() -> BatteryReading? {
        var raw = PBBatteryStats()
        guard pb_read_battery(&raw) else { return nil }
        return BatteryReading(percent: raw.percent, isCharging: raw.charging, onACPower: raw.on_ac)
    }

    static func sysctlString(_ name: String) -> String {
        var length = 0
        guard sysctlbyname(name, nil, &length, nil, 0) == 0, length > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: length)
        guard sysctlbyname(name, &buffer, &length, nil, 0) == 0 else { return "" }
        return String(cString: buffer)
    }
}
