import SwiftUI
import MonitorCore

struct StudioOptions: Codable, Equatable {
    var menuBar = MenuOptions()
    var sampling = SamplingOptions()
    var order = MonitorSection.allCases
    var width = 272
    var dividers = true
    var showIcons = true
    var hover = true
    var wheel = true
    var cpuMetric = "总使用率"
    var cpuAccessory = "GPU"
    var cpuGraph = true
    var coreColors = true
    var coreFilter = "全部"
    var cpuStart = "默认概览"
    var memoryMetric = "已用 / 总量"
    var memoryPressure = true
    var composition = true
    var networkBits = false
    var uploadFirst = false
    var networkGraph = true
    var interface = ""
    var networkStart = "默认概览"
    var sensor = ""
    var fahrenheit = false
    var fanSummary = "全部转速"
    var hiddenSensors = Set<String>()
    var sensorNames = [String:String]()
    var batteryMetric = "供电状态"
    var peripherals = true
    var hideCharts = Set<MonitorSection>()
    var historySeconds = 60
    var rules = RuleOptions()

    var isValid: Bool {
        order.count == MonitorSection.allCases.count && Set(order) == Set(MonitorSection.allCases)
            && [272,300,336].contains(width) && HistoryRange(rawValue: historySeconds) != nil
            && rules.isValid && menuBar.isValid && sampling.isValid
    }

    func sensorName(_ sensor: SensorValue) -> String {
        guard let alias = sensorNames[sensor.id], !alias.isEmpty else { return sensor.name }
        return alias
    }

    func temperature(_ c: Double) -> String {
        fahrenheit ? String(format: "%.1f°F", c * 1.8 + 32) : String(format: "%.1f°C", c)
    }

    func speed(_ bytes: Double?) -> String {
        guard let bytes else { return "—" }
        if !networkBits { return Format.rate(bytes) }
        let bits = bytes * 8
        if bits >= 1e9 { return String(format: "%.1f Gb/s", bits / 1e9) }
        if bits >= 1e6 { return String(format: "%.1f Mb/s", bits / 1e6) }
        if bits >= 1000 { return String(format: "%.0f Kb/s", bits / 1000) }
        return String(format: "%.0f b/s", bits)
    }
}

extension DisplayPreferences {
    var validProfile: Bool {
        !menu.isEmpty && !panel.isEmpty && menu.isSubset(of: Self.items) && panel.isSubset(of: Self.items)
            && [1, 2, 5].contains(seconds) && options.isValid && diskOptions.isValid
    }
}

@MainActor extension MonitorStore {
    var style: StudioOptions { display.options }
    var machineHeaderHeight: CGFloat { machineExpanded ? 118 : 40 }
    var overviewHeight: CGFloat {
        let extra = visibleSections.contains(.disk) ? max(0, shownVolumes.count - 1) * 32 : 0
        return machineHeaderHeight + CGFloat(54 + visibleSections.count * 54 + extra)
    }
    var panelWidth: CGFloat { CGFloat(style.width) }
    var primaryTemperature: Double? {
        switch style.sensor {
        case "max": return sensors.temperatures.filter { $0.category == "CPU" }.map(\.value).max()
        case "": return sensors.cpuTemperature
        default: return sensors.temperatures.first { $0.id == style.sensor }?.value
        }
    }
    var overviewSpeeds: (down: Double?, up: Double?) {
        if style.interface.isEmpty {
            return (snapshot?.network.downloadBytesPerSecond, snapshot?.network.uploadBytesPerSecond)
        }
        let link = snapshot?.links.interfaces.first { $0.id == style.interface }
        return (link?.download, link?.upload)
    }
}
