import SwiftUI

struct GPUDetailView: View {
    @ObservedObject var store: MonitorStore
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            DetailLabel(text: store.gpu.deviceName, trailing: store.gpu.coreCount.map { "\($0) 核 GPU" } ?? "")
            HStack {
                StatPair(label: "GPU 利用率", value: percent(store.gpu.utilization), color: Palette.network)
                StatPair(label: "渲染器", value: percent(store.gpu.rendererUtilization))
                StatPair(label: "平铺器", value: percent(store.gpu.tilerUtilization))
            }
            HistoryChart(store: store, choices: [.init("gpu", "利用率"),
                .init("active.GPU", "活跃占比", secondary: "scaled.GPU", other: "频率加权"),
                .init("watts.GPU", "GPU 功耗", unit: " W"), .init("gpuMemory", "共享内存", unit: " GiB")], color: Palette.network)
            SectionRule()
            KeyValueRow(label: "共享 / 驱动内存占用", value: store.gpu.deviceMemoryBytes.map(Format.bytes) ?? "不可读取")
            if let bytes = store.gpu.allocatedBytes { KeyValueRow(label: "驱动已分配（含预留）", value: Format.bytes(bytes)) }
            KeyValueRow(label: "GPU 活跃均频", value: store.snapshot?.chip.activeMHz["GPUPH"].map { String(format: "%.0f MHz", $0) } ?? "—")
            KeyValueRow(label: "GPU 估算功率", value: store.snapshot?.chip.watts["GPU"].map { String(format: "%.2f W", $0) } ?? "—")
            ForEach(store.sensors.temperatures.filter { $0.category == "GPU" }) { value in
                KeyValueRow(label: value.name, value: String(format: "%.1f°C", value.value))
            }
            EnergyLeaders(store: store, gpu: true)
            Text("Apple Silicon 使用统一内存；这里是 GPU 驱动报告的实际在用内存，不是独立显存容量。")
                .font(.system(size: 10)).foregroundStyle(.secondary)
            if store.gpu.utilization == nil {
                Text("当前驱动未提供可读取的 GPU 利用率。").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }
    private func percent(_ value: Double?) -> String { value.map { Format.percent($0, decimals: 1) } ?? "—" }
}
