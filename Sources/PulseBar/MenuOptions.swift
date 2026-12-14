import Foundation

enum MenuMetric: String, Codable, CaseIterable {
    case cpu = "CPU", gpu = "GPU", memory = "内存", disk = "磁盘", network = "网络"
    case temperature = "温度", fan = "风扇", battery = "电池", power = "功耗"

    var section: MonitorSection {
        switch self {
        case .cpu, .gpu, .power: return .cpu
        case .temperature, .fan: return .system
        case .memory: return .memory
        case .disk: return .disk
        case .network: return .network
        case .battery: return .battery
        }
    }

    var caption: String {
        switch self {
        case .cpu, .gpu: return rawValue
        case .memory: return "MEM"
        case .disk: return "DSK"
        case .network: return "NET"
        case .temperature: return "TMP"
        case .fan: return "FAN"
        case .battery: return "BAT"
        case .power: return "PWR"
        }
    }

    var styles: [MenuStyleChoice] {
        let common: [MenuStyleChoice] = [.number, .custom]
        switch self {
        case .cpu: return [.cores, .curve, .meter] + common
        case .memory: return [.meter, .curve, .free] + common
        case .disk: return [.meter, .free] + common
        case .gpu: return [.curve, .meter] + common
        case .network: return [.rates, .curve] + common
        case .temperature: return common + [.curve]
        case .battery: return common + [.meter]
        case .fan, .power: return common
        }
    }

    var unit: String {
        switch self {
        case .network: return "MB/s"
        case .temperature: return "°C"
        case .fan: return "RPM"
        case .power: return "W"
        default: return "%"
        }
    }

    var measure: String {
        switch self {
        case .network: return "下载"
        case .disk, .memory: return "已用"
        default: return rawValue
        }
    }
}

enum MenuStyleChoice: String, CaseIterable, Codable {
    case cores = "每核柱图", curve = "曲线", meter = "比例条", number = "数值"
    case custom = "自定义", rates = "上下行", free = "剩余容量"
}

enum MenuRule: String, CaseIterable, Codable {
    case always = "始终显示", available = "有读数时", above = "高于阈值", below = "低于阈值"
    case battery = "使用电池时", charging = "接入电源时"
}

struct MenuWidget: Codable, Identifiable, Equatable {
    var id: String
    let metric: MenuMetric
    var style: MenuStyleChoice
    var label = true
    var color: GraphTint?
    var decimals = 0
    var width = 0
    var fontSize = 11
    var border = true
    var condition = MenuRule.always
    var threshold = 70.0
    var device = ""
    var pattern = "{value}"
    var bits = false
    var reverse = false

    init(_ metric: MenuMetric, id: String = UUID().uuidString) {
        self.id = id
        self.metric = metric
        style = metric.styles.first ?? .number
    }

    var preferredWidth: Int {
        if width > 0 { return width }
        let extra = label ? 10 : 0
        switch style {
        case .cores, .curve: return 60 + extra
        case .meter: return 12 + extra
        case .custom: return 104
        case .rates: return (bits || decimals > 0 ? 70 : 49) + extra
        case .free: return 72 + extra
        case .number:
            let digits = metric == .fan ? 9 : metric == .network ? 11 : 5
            return extra + (digits + (decimals == 0 ? 0 : decimals + 1)) * fontSize * 2 / 3
        }
    }

    var valid: Bool {
        !id.isEmpty && id.utf8.count <= 64 && metric.styles.contains(style)
        && (0...2).contains(decimals) && (width == 0 || (24...240).contains(width))
        && (8...15).contains(fontSize) && (0...50000).contains(threshold)
        && device.utf8.count <= 4096 && pattern.count <= 100 && pattern.utf8.count <= 1024
    }

    func visible(value: Double?, ac: Bool?) -> Bool {
        switch condition {
        case .always: return true
        case .available: return value != nil
        case .above: return value.map { $0 > threshold } ?? false
        case .below: return value.map { $0 < threshold } ?? false
        case .battery: return ac == false
        case .charging: return ac == true
        }
    }

    // Volume names containing braces must not be expanded again.
    func expanded(_ variables: [String: String]) -> String? {
        var source = pattern[...], result = ""
        while let first = source.firstIndex(where: { $0 == "{" || $0 == "}" }) {
            guard source[first] == "{", let close = source[first...].firstIndex(of: "}"),
                  let replacement = variables[String(source[source.index(after: first)..<close])] else { return nil }
            result += String(source[..<first]) + replacement
            source = source[source.index(after: close)...]
        }
        result += source
        return result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : result
    }
}

struct MenuOptions: Equatable, Codable {
    var widgets: [MenuWidget] = []
    var spacing = 0
    static let maxWidgets = 16
    var isValid: Bool {
        (0...14).contains(spacing) && widgets.count <= Self.maxWidgets
            && active(Set(DisplayPreferences.items)).count <= Self.maxWidgets
            && Set(widgets.map(\.id)).count == widgets.count && widgets.allSatisfy(\.valid)
            && widgets.allSatisfy { !$0.id.hasPrefix("base-") || $0.id == "base-" + $0.metric.section.rawValue }
    }

    func active(_ menu: Set<MonitorSection>) -> [MenuWidget] {
        var result = widgets.filter { menu.contains($0.metric.section) }
        for section in DisplayPreferences.items where menu.contains(section) {
            if !result.contains(where: { $0.metric.section == section }),
               let metric = MenuMetric.allCases.first(where: { $0.section == section }) {
                result.append(MenuWidget(metric, id: "base-" + section.rawValue))
            }
        }
        return result
    }
}
