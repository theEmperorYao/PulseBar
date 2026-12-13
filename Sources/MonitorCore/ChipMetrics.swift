import Foundation
import IOKit
import Darwin

public struct ChipMetrics: Codable, Sendable {
    public var macmon: MacmonReading?
    public var frequencyChannels: [String] = []
    public var watts: [String: Double] = [:]
    public var activeMHz: [String: Double] = [:]
    public static let empty = ChipMetrics()

    static func average(_ states: [(Double, Int64)]) -> Double? {
        let ticks = states.reduce(0.0) { $0 + Double($1.1) }
        guard ticks > 0, states.allSatisfy({ $0.0 > 0 && $0.1 >= 0 }) else { return nil }
        return states.reduce(0.0) { $0 + $1.0 * Double($1.1) } / ticks
    }
}

// IOReport is optional. Keep symbols local and only subscribe to the measured groups.
final class ChipSampler {
    private typealias Dict = CFDictionary
    private typealias CopyGroup = @convention(c) (CFString, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<Dict>?
    private typealias Subscribe = @convention(c) (CFTypeRef?, Dict, UnsafeMutablePointer<Unmanaged<Dict>?>, UInt64, CFTypeRef?) -> Unmanaged<CFTypeRef>?
    private typealias Sample = @convention(c) (CFTypeRef, Dict, CFTypeRef?) -> Unmanaged<Dict>?
    private typealias Delta = @convention(c) (Dict, Dict, CFTypeRef?) -> Unmanaged<Dict>?
    private typealias Value = @convention(c) (Dict, Int32) -> Int64
    private typealias Unit = @convention(c) (Dict) -> Unmanaged<CFString>?
    private typealias Count = @convention(c) (Dict) -> Int32
    private typealias State = @convention(c) (Dict, Int32) -> Unmanaged<CFString>?
    private struct Group {
        let subscription: CFTypeRef
        let channels: Dict
        var previous: Dict?
    }
    private static let library = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY | RTLD_LOCAL)
    private var groups = [Group]()
    private let read: Sample, delta: Delta, value: Value, unit: Unit, channelName: Unit, count: Count, state: State, residency: Value
    private var lastTime: TimeInterval = 0
    private var frequencyChannels = Set<String>()
    private var tables = [String: [Double]]()

    init?() {
        guard let handle = Self.library else { return nil }
        func symbol<T>(_ name: String) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: T.self) }
        }
        guard let copy: CopyGroup = symbol("IOReportCopyChannelsInGroup"),
              let subscribe: Subscribe = symbol("IOReportCreateSubscription"),
              let read: Sample = symbol("IOReportCreateSamples"),
              let delta: Delta = symbol("IOReportCreateSamplesDelta"),
              let value: Value = symbol("IOReportSimpleGetIntegerValue"),
              let unit: Unit = symbol("IOReportChannelGetUnitLabel"),
              let channelName: Unit = symbol("IOReportChannelGetChannelName"),
              let count: Count = symbol("IOReportStateGetCount"),
              let state: State = symbol("IOReportStateGetNameForIndex"),
              let residency: Value = symbol("IOReportStateGetResidency") else { return nil }
        self.read = read; self.delta = delta; self.value = value; self.unit = unit
        self.channelName = channelName; self.count = count; self.state = state; self.residency = residency
        for (name, subgroup) in [("Energy Model", nil), ("CPU Stats", "CPU Core Performance States"), ("GPU Stats", "GPU Performance States")] {
            guard let channels = copy(name as CFString, subgroup as CFString?, 0, 0, 0)?.takeRetainedValue() else { continue }
            var active: Unmanaged<Dict>?
            let sub = subscribe(nil, channels, &active, 0, nil)?.takeRetainedValue()
            let selected = active?.takeRetainedValue()
            if let sub { groups.append(Group(subscription: sub, channels: selected ?? channels)) }
        }
        // Only use the DVFS table mapping checked on this particular SoC.
        guard SystemSampler.sysctlString("machdep.cpu.brand_string") == "Apple M1 Pro" else { return }
        let pmgr = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/arm-io/pmgr")
        guard pmgr != 0 else { return }
        defer { IOObjectRelease(pmgr) }
        for (key, number) in [("ECPU",1), ("PCPU0",5), ("PCPU1",13), ("GPUPH",9)] {
            guard let data = IORegistryEntryCreateCFProperty(pmgr, "voltage-states\(number)-sram" as CFString, nil, 0)?.takeRetainedValue() as? Data,
                  !data.isEmpty, data.count % 8 == 0 else { continue }
            tables[key] = data.withUnsafeBytes { bytes in
                stride(from: 0, to: data.count, by: 8).map { Double(bytes.loadUnaligned(fromByteOffset: $0, as: UInt32.self)) / 1e6 }
            }
        }
    }

    func sample(at now: TimeInterval) -> ChipMetrics {
        var result = ChipMetrics()
        let seconds = now - lastTime
        lastTime = now
        for i in groups.indices {
            let previous = groups[i].previous
            let current = read(groups[i].subscription, groups[i].channels, nil)?.takeRetainedValue()
            groups[i].previous = current
            guard let previous, let current, seconds > 0, seconds < 10,
                  let changes = delta(previous, current, nil)?.takeRetainedValue(),
                  let channels = (changes as NSDictionary)["IOReportChannels"] as? [NSDictionary] else { continue }
            for entry in channels {
                guard let name = channelName(entry as CFDictionary)?.takeUnretainedValue() as String? else { continue }
                let channel = entry as CFDictionary
                if let label = ["CPU Energy":"CPU", "GPU Energy":"GPU", "ANE0":"ANE", "DRAM0":"DRAM"][name],
                   let suffix = unit(channel)?.takeUnretainedValue() as String?,
                   let divisor = ["mJ":1e3, "uJ":1e6, "nJ":1e9, "J":1.0][suffix] {
                    let watts = Double(value(channel, 0)) / divisor / seconds
                    // Some drivers expose frozen counters. No delta is not proof of zero consumption.
                    if watts > 0 && watts < 1000 { result.watts[label] = watts }
                } else if let key = tables.keys.first(where: { name.hasPrefix($0) }), let table = tables[key] {
                    frequencyChannels.insert(name)
                    result.activeMHz[name] = frequency(channel, table: table, gpu: name == "GPUPH")
                }
            }
        }
        result.frequencyChannels = frequencyChannels.sorted()
        return result
    }

    private func frequency(_ channel: Dict, table: [Double], gpu: Bool) -> Double? {
        let length = count(channel)
        guard (2...64).contains(length) else { return nil }
        var samples = [(Double, Int64)]()
        for index in 0..<length {
            let ticks = residency(channel, index)
            guard ticks != 0 else { continue }
            guard let name = state(channel, index)?.takeUnretainedValue() as String? else { return nil }
            if ["OFF", "IDLE", "DOWN"].contains(name) { continue }
            guard name.first == (gpu ? "P" : "V"), let n = Int(name.dropFirst().prefix(while: { $0.isNumber })),
                  table.indices.contains(n) else { return nil }
            samples.append((table[n], ticks))
        }
        return ChipMetrics.average(samples)
    }
}
