import SwiftUI
import MonitorCore

struct CoreFrequencyView: View {
    let metrics: ChipMetrics
    var body: some View {
        let channels = metrics.frequencyChannels.filter { $0.contains("CPU") }
        if !channels.isEmpty {
            SectionRule()
            DetailLabel(text: "活跃均频", trailing: "硬件通道 · MHz")
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 5) {
                ForEach(channels, id: \.self) { name in
                    HStack {
                        Text(name).foregroundStyle(.secondary)
                        Spacer()
                        Text(metrics.activeMHz[name].map { String(format: "%.0f", $0) } ?? "—")
                    }.font(.system(size: 11, design: .monospaced)).padding(.horizontal, 7)
                }
            }
            Text("按活跃状态驻留时间加权，排除空闲。ECPU 为能效核，PCPU 为性能核，通道编号独立于上方逻辑核。")
                .font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}

struct ChipPowerView: View {
    let metrics: ChipMetrics
    let electrical: [SensorValue]
    var body: some View {
        if !electrical.isEmpty || !metrics.frequencyChannels.isEmpty || !metrics.watts.isEmpty {
            SectionRule()
            DetailLabel(text: "功率与电气读数", trailing: "AppleSMC · IOReport")
            VStack(spacing: 6) {
                ForEach(electrical) { sensor in
                    KeyValueRow(label: sensor.name, value: String(format: "%.2f ", sensor.value) + sensor.unit)
                }
                ForEach(["Chip", "CPU", "GPU", "ANE", "DRAM", "DCS"], id: \.self) { name in
                    KeyValueRow(label: name + " 估算功率", value: metrics.watts[name].map { String(format: "%.2f W", $0) } ?? "—")
                }
            }
            Text("芯片功率由能耗计数估算。DCS 为内存控制器，不可读时显示 —。")
                .font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}
