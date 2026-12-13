import Foundation

public enum CoreKind: String, Codable, Sendable { case performance, efficiency, unknown }

public struct CoreReading: Identifiable, Codable, Sendable {
    public let id: Int
    public let kind: CoreKind
    public let usage: Double
    public init(id: Int, kind: CoreKind, usage: Double) {
        self.id = id; self.kind = kind; self.usage = usage
    }
}

public struct CPUReading: Codable, Sendable {
    public let usage: Double
    public let user: Double
    public let system: Double
    public let cores: [CoreReading]
    public let loadAverage: [Double]
    public let uptime: TimeInterval
    public let performanceCoreCount: Int
    public let efficiencyCoreCount: Int
    public init(usage: Double, user: Double, system: Double, cores: [CoreReading], loadAverage: [Double], uptime: TimeInterval, performanceCoreCount: Int, efficiencyCoreCount: Int) {
        self.usage = usage; self.user = user; self.system = system; self.cores = cores
        self.loadAverage = loadAverage; self.uptime = uptime
        self.performanceCoreCount = performanceCoreCount; self.efficiencyCoreCount = efficiencyCoreCount
    }
    public static let empty = CPUReading(usage: 0, user: 0, system: 0, cores: [], loadAverage: [], uptime: 0, performanceCoreCount: 0, efficiencyCoreCount: 0)
}

public struct VMDetails: Codable, Sendable {
    public let app, active, inactive, free, speculative, purgeable: UInt64
    public let swapTotal: UInt64?
    public let pageins, pageouts, swapins, swapouts, compressions, decompressions: UInt64
}

public struct MemoryReading: Codable, Sendable {
    public let total: UInt64
    public let used: UInt64
    public let wired: UInt64
    public let compressed: UInt64
    public let cached: UInt64
    public let swapUsed: UInt64
    public let pressure: String
    public var details: VMDetails?
    public init(total: UInt64, used: UInt64, wired: UInt64, compressed: UInt64, cached: UInt64, swapUsed: UInt64, pressure: String) {
        self.total = total; self.used = used; self.wired = wired; self.compressed = compressed
        self.cached = cached; self.swapUsed = swapUsed; self.pressure = pressure
    }
    public static let empty = MemoryReading(total: 0, used: 0, wired: 0, compressed: 0, cached: 0, swapUsed: 0, pressure: "未知")
}

public struct NetworkReading: Codable, Sendable {
    public let downloadBytesPerSecond: Double
    public let uploadBytesPerSecond: Double
    public let receivedBytes: UInt64
    public let sentBytes: UInt64
    public let interfaceName: String
    public let localAddress: String
    public init(downloadBytesPerSecond: Double, uploadBytesPerSecond: Double, receivedBytes: UInt64, sentBytes: UInt64, interfaceName: String, localAddress: String) {
        self.downloadBytesPerSecond = downloadBytesPerSecond; self.uploadBytesPerSecond = uploadBytesPerSecond
        self.receivedBytes = receivedBytes; self.sentBytes = sentBytes
        self.interfaceName = interfaceName; self.localAddress = localAddress
    }
    public static let empty = NetworkReading(downloadBytesPerSecond: 0, uploadBytesPerSecond: 0, receivedBytes: 0, sentBytes: 0, interfaceName: "未连接", localAddress: "—")
}

public struct DiskReading: Codable, Sendable {
    public let total: UInt64
    public let available: UInt64
    public init(total: UInt64, available: UInt64) { self.total = total; self.available = available }
    public static let empty = DiskReading(total: 0, available: 0)
}

public struct BatteryReading: Codable, Sendable {
    public let percent: Double
    public let isCharging: Bool
    public let onACPower: Bool
    public init(percent: Double, isCharging: Bool, onACPower: Bool) {
        self.percent = percent; self.isCharging = isCharging; self.onACPower = onACPower
    }
}

public struct SystemSnapshot: Codable, Sendable {
    public let timestamp: Date
    public let cpu: CPUReading
    public let memory: MemoryReading
    public let network: NetworkReading
    public let disk: DiskReading
    public let battery: BatteryReading?
    public var storage: StorageMetrics = .empty
    public var links: LinkMetrics = .empty
    public var power: PowerMetrics = .empty
    public var chip: ChipMetrics = .empty
    public init(timestamp: Date, cpu: CPUReading, memory: MemoryReading, network: NetworkReading, disk: DiskReading, battery: BatteryReading?) {
        self.timestamp = timestamp; self.cpu = cpu; self.memory = memory; self.network = network
        self.disk = disk; self.battery = battery
    }
    public static let empty = SystemSnapshot(timestamp: .distantPast, cpu: .empty, memory: .empty, network: .empty, disk: .empty, battery: nil)
}
