import SwiftUI
import MonitorCore

enum GraphTint: String, CaseIterable, Codable {
    case blue = "蓝色", mint = "薄荷", violet = "紫色", amber = "琥珀", pink = "粉色"
    var ink: NSColor {
        switch self {
        case .blue: return .systemBlue
        case .mint: return .systemMint
        case .violet: return .systemPurple
        case .amber: return .systemOrange
        case .pink: return .systemPink
        }
    }
}

struct DisplayPreferences: Codable, Equatable {
    static let key = "PulseBar.display.v1"
    static let items: [MonitorSection] = [.cpu, .memory, .disk, .network, .system, .battery]
    static let combined: Set<MonitorSection> = [.cpu, .memory, .disk, .network]
    var menu = combined
    var panel = Set(items)
    var hiddenVolumes = Set<String>()
    var primary = "/"
    var tint: GraphTint = .blue
    var seconds = 1
    var disks: DiskOptions?
    var studio: StudioOptions?
    var options: StudioOptions {
        get { studio ?? StudioOptions() }
        set { studio = newValue }
    }
    var diskOptions: DiskOptions {
        get { disks ?? DiskOptions() }
        set { disks = newValue }
    }

    static func load(_ defaults: UserDefaults) -> Self {
        if let data = defaults.data(forKey: key), let value = try? JSONDecoder().decode(Self.self, from: data),
           value.validProfile { return value }
        var result = Self()
        if defaults.string(forKey: "PulseBar.statusLayout") == "cpu" { result.menu = [.cpu] }
        return result
    }

    func save(_ defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    func selected(in volumes: [MountedVolume]) -> MountedVolume? {
        let shown = volumes.filter { $0.local && !hiddenVolumes.contains($0.key) }
        return shown.first { $0.key == primary } ?? shown.first { $0.id == "/" } ?? shown.first
    }
}

extension MountedVolume {
    var symbol: String { local ? (internalDevice == false ? "externaldrive" : "internaldrive") : "network" }
    var location: String {
        if !local { return "网络" }
        if id == "/" { return "启动盘" }
        guard let internalDevice else { return "本地" }
        return internalDevice ? "内置" : "外接"
    }
    var fraction: Double { 1 - Double(available) / Double(max(1, total)) }
}

@MainActor extension MonitorStore {
    var volumes: [MountedVolume] {
        display.diskOptions.sorted(snapshot?.storage.volumes ?? [])
    }
    var selectedVolume: MountedVolume? { display.selected(in: volumes) }
    var shownVolumes: [MountedVolume] {
        let shown = volumes.filter { !display.hiddenVolumes.contains($0.key) }
        // Keep the dashboard usable if every previously visible volume was ejected.
        return shown.isEmpty ? volumes.filter { $0.id == "/" } : shown
    }
    var inspectedVolume: MountedVolume? {
        shownVolumes.first(where: { $0.id == hoveredVolumeID }) ?? selectedVolume ?? shownVolumes.first
    }
    var diskName: String { selectedVolume.map(display.volumeName) ?? "启动盘" }
    var displayedDisk: DiskReading {
        guard let volume = selectedVolume, volume.id != "/" else { return snapshot?.disk ?? .empty }
        return DiskReading(total: volume.total, available: volume.available)
    }
}
