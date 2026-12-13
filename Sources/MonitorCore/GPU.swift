import Foundation
import SystemBridge

public struct GPUReading: Codable, Sendable {
    public let deviceName: String
    public let utilization: Double?
    public let rendererUtilization: Double?
    public let tilerUtilization: Double?
    /// IOAccelerator's "In use system memory" (shared/driver memory on Apple Silicon),
    /// not dedicated VRAM capacity or the registry's much larger allocated reservation.
    public let deviceMemoryBytes: UInt64?
    public let coreCount: Int?
    public private(set) var allocatedBytes: UInt64?

    public init(deviceName: String, utilization: Double?, rendererUtilization: Double?, tilerUtilization: Double?, deviceMemoryBytes: UInt64?, coreCount: Int?, allocatedBytes: UInt64? = nil) {
        self.allocatedBytes = allocatedBytes
        self.deviceName = deviceName
        self.utilization = Self.percentage(utilization)
        self.rendererUtilization = Self.percentage(rendererUtilization)
        self.tilerUtilization = Self.percentage(tilerUtilization)
        self.deviceMemoryBytes = deviceMemoryBytes
        self.coreCount = coreCount.flatMap { $0 > 0 ? $0 : nil }
    }

    public static let empty = GPUReading(deviceName: "GPU", utilization: nil, rendererUtilization: nil,
                                         tilerUtilization: nil, deviceMemoryBytes: nil, coreCount: nil)

    private static func percentage(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return min(100, max(0, value))
    }
}

/// Native registry reader with no shell, elevated permissions, or speculative frequency values.
/// For a multi-GPU machine this selects one accelerator deterministically; it does not
/// report a fabricated aggregate or mix fields from different devices.
public final class GPUSampler {
    public init() {}

    public func sample() -> GPUReading {
        var raw = PBGPUStats()
        guard pb_read_gpu(&raw) else { return .empty }
        let name = withUnsafePointer(to: &raw.device_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: 128) { String(cString: $0) }
        }
        return GPUReading(deviceName: name,
                          utilization: raw.has_utilization ? raw.utilization : nil,
                          rendererUtilization: raw.has_renderer_utilization ? raw.renderer_utilization : nil,
                          tilerUtilization: raw.has_tiler_utilization ? raw.tiler_utilization : nil,
                          deviceMemoryBytes: raw.has_device_memory ? raw.device_memory_bytes : nil,
                          coreCount: raw.has_core_count ? Int(raw.core_count) : nil,
                          allocatedBytes: raw.has_allocated ? raw.allocated_bytes : nil)
    }
}
