# Shared implementation contract

Public types in module `MonitorCore`; all reading structs should conform to `Sendable`, `Codable` where convenient, and use Foundation only. All numeric rates/percentages are raw numeric values, not formatted strings.

## System models (owned by system agent)
```
public enum CoreKind: String, Codable, Sendable { case performance, efficiency, unknown }
public struct CoreReading: Identifiable, Codable, Sendable {
  public let id: Int // zero-based actual logical CPU index
  public let kind: CoreKind
  public let usage: Double // 0...100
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
}
public struct MemoryReading: Codable, Sendable {
  public let total: UInt64
  public let used: UInt64
  public let wired: UInt64
  public let compressed: UInt64
  public let cached: UInt64
  public let swapUsed: UInt64
  public let pressure: String // Chinese label, actual OS pressure if available; otherwise "未知"
}
public struct NetworkReading: Codable, Sendable {
  public let downloadBytesPerSecond: Double
  public let uploadBytesPerSecond: Double
  public let receivedBytes: UInt64 // cumulative since monitor start, not "today"
  public let sentBytes: UInt64
  public let interfaceName: String
  public let localAddress: String
}
public struct DiskReading: Codable, Sendable {
  public let total: UInt64
  public let available: UInt64
}
public struct BatteryReading: Codable, Sendable {
  public let percent: Double
  public let isCharging: Bool
  public let onACPower: Bool
}
public struct SystemSnapshot: Codable, Sendable {
  public let timestamp: Date
  public let cpu: CPUReading
  public let memory: MemoryReading
  public let network: NetworkReading
  public let disk: DiskReading
  public let battery: BatteryReading?
}
public final class SystemSampler {
  public init()
  public func sample() -> SystemSnapshot
}
```
Constructors of reading structs should be public for tests / fallback data. Agent may add static `.empty` values.

## Process models & services (owned by process agent)
```
public struct ProcessIdentity: Hashable, Codable, Sendable {
  public let pid: Int32
  public let startTime: UInt64 // microseconds since epoch
  public let uid: UInt32
}
public struct ProcessReading: Identifiable, Codable, Sendable {
  public var id: ProcessIdentity { identity }
  public let identity: ProcessIdentity
  public let name: String
  public let executablePath: String
  public let cpuPercent: Double // normalized to system capacity, 0...100
  public let residentBytes: UInt64
  public let canTerminate: Bool
  public let restrictionReason: String?
}
public final class ProcessSampler {
  public init()
  public func sample() -> [ProcessReading]
}
public enum ProcessAction: String { case quit, terminate, forceKill }
public final class ProcessController {
  public init()
  @MainActor public func perform(_ action: ProcessAction, on identity: ProcessIdentity) throws
  // normal quit uses NSRunningApplication terminate; no silent escalation
}
```
Process agent may add helper for disposable-process identity, errors, tests. C shim is target `ProcessBridge` and should link libproc. System shim is target `SystemBridge` and may link IOKit. No GUI calls from a background sampler. Sampling classes are serialized by the app on one background queue.
