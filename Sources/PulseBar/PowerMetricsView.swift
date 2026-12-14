import SwiftUI
import MonitorCore

struct PowerMetricsView: View {
    let metrics: PowerMetrics
    var peripherals = true

    var body: some View {
        if metrics.systemWatts != nil || metrics.inputWatts != nil || metrics.adapterWatts != nil {
            SectionRule()
            DetailLabel(text: "供电", trailing: "每 10 秒采样")
            HStack {
                if let watts = metrics.systemWatts {
                    StatPair(label: "系统负载功率", value: String(format: "%.1f W", watts), color: Palette.cpu)
                }
                if let watts = metrics.inputWatts {
                    StatPair(label: "输入功率", value: String(format: "%.1f W", watts))
                }
                if let watts = metrics.adapterWatts { StatPair(label: "适配器额定", value: "\(watts) W") }
            }
            electrical("输入", volts: metrics.inputVolts, amps: metrics.inputAmps)
        }
        if metrics.cycles != nil || metrics.batteryVolts != nil || metrics.designMAh != nil || metrics.minutesToFull != nil || metrics.minutesToEmpty != nil {
            SectionRule()
            DetailLabel(text: "电池状态")
            KeyValueRow(label: metrics.minutesToFull != nil ? "预计充满" : "预计续航",
                        value: (metrics.minutesToFull ?? metrics.minutesToEmpty).map { "\($0) 分钟" } ?? "—")
            if let cycles = metrics.cycles {
                KeyValueRow(label: metrics.designCycles == nil ? "循环次数" : "循环次数 / 设计次数",
                            value: "\(cycles)" + (metrics.designCycles.map { " / \($0)" } ?? ""))
            }
            if let percent = metrics.nominalPercent {
                KeyValueRow(label: "标称容量 / 设计容量", value: Format.percent(percent, decimals: 1))
            }
            if let remaining = metrics.remainingMAh { KeyValueRow(label: "剩余容量", value: "\(remaining) mAh") }
            if let full = metrics.fullMAh { KeyValueRow(label: "当前满充容量", value: "\(full) mAh") }
            if let design = metrics.designMAh { KeyValueRow(label: "设计容量", value: "\(design) mAh") }
            electrical("电池", volts: metrics.batteryVolts, amps: metrics.batteryAmps)
        }
        if peripherals && !metrics.peripherals.isEmpty {
            SectionRule()
            DetailLabel(text: "外设电量")
            ForEach(metrics.peripherals.indices, id: \.self) { index in
                let item = metrics.peripherals[index]
                KeyValueRow(label: item.name, value: "\(item.percent)%")
            }
        }
    }

    @ViewBuilder private func electrical(_ source: String, volts: Double?, amps: Double?) -> some View {
        if let volts { KeyValueRow(label: source + "电压", value: String(format: "%.2f V", volts)) }
        if let amps { KeyValueRow(label: source + "电流", value: String(format: "%.3f A", amps)) }
    }
}
