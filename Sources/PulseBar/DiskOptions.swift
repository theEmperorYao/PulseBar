import SwiftUI
import MonitorCore

struct DiskOptions: Codable, Equatable {
    enum Sort: String, Codable, CaseIterable {
        case manual = "手动", name = "名称", location = "设备类型"
    }
    enum Reading: String, Codable, CaseIterable {
        case free = "剩余空间", freePercent = "剩余比例", used = "已用空间", usedPercent = "已用比例", total = "总容量"
    }
    enum Unit: String, Codable, CaseIterable {
        case automatic = "自动", gb = "GB", gib = "GiB", tb = "TB", tib = "TiB"
        var divisor: Double {
            switch self {
            case .automatic, .gb: return 1e9
            case .gib: return 1073741824
            case .tb: return 1e12
            case .tib: return 1099511627776
            }
        }
    }
    struct Limit: Codable, Equatable {
        var value = 10
        var percentage = true
    }
    var showBars = true
    var showNetwork = false
    var sort = Sort.manual
    var reading = Reading.free
    var unit = Unit.automatic
    var decimals = 1
    var order = [String]()
    var aliases = [String: String]()
    var limits = [String: Limit]()

    var isValid: Bool {
        (0...2).contains(decimals) && aliases.values.allSatisfy { $0.count <= 50 } &&
        limits.values.allSatisfy { (1...($0.percentage ? 100 : 10000)).contains($0.value) }
    }

    func sorted(_ volumes: [MountedVolume]) -> [MountedVolume] {
        volumes.filter { $0.local || showNetwork }.sorted { a, b in
            switch sort {
            case .manual:
                let x = order.firstIndex(of: a.key) ?? Int.max
                let y = order.firstIndex(of: b.key) ?? Int.max
                if x != y { return x < y }
            case .name:
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            case .location:
                if a.local != b.local { return a.local }
                if a.internalDevice != b.internalDevice { return a.internalDevice == true || (a.internalDevice == false && b.internalDevice == nil) }
            }
            return a.id < b.id
        }
    }

    func capacity(_ bytes: UInt64) -> String {
        if unit == .automatic, bytes < 1_000_000_000 { return Format.capacity(bytes) }
        let resolved = unit == .automatic ? (bytes >= 1_000_000_000_000 ? Unit.tb : .gb) : unit
        let value = Double(bytes) / resolved.divisor
        let result = String(format: "%.*f", max(0, min(2, decimals)), value)
        return result + " " + resolved.rawValue
    }
}

extension DisplayPreferences {
    func volumeName(_ v: MountedVolume) -> String {
        let alias = diskOptions.aliases[v.key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return alias.isEmpty ? v.name : alias
    }
    func volumeValue(_ v: MountedVolume) -> String {
        let options = diskOptions
        switch options.reading {
        case .free: return options.capacity(v.available)
        case .freePercent: return Format.percent((1 - v.fraction) * 100, decimals: min(2, max(0, options.decimals)))
        case .used: return options.capacity(v.total - min(v.total, v.available))
        case .usedPercent: return Format.percent(v.fraction * 100, decimals: min(2, max(0, options.decimals)))
        case .total: return options.capacity(v.total)
        }
    }
    func lowSpace(_ v: MountedVolume) -> Bool {
        guard let limit = diskOptions.limits[v.key], v.total > 0 else { return false }
        let free = limit.percentage ? Double(v.available) * 100 / Double(v.total) : Double(v.available) / 1e9
        return free < Double(limit.value)
    }
}
