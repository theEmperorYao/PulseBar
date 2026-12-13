import SwiftUI
import MonitorCore

struct StorageMetricsView: View {
    let metrics: StorageMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if metrics.drives.isEmpty {
                Text("暂无可读取的物理盘活动数据").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(metrics.drives) { drive in
                SectionRule()
                DetailLabel(text: drive.name, trailing: drive.device)
                HStack {
                    StatPair(label: "读取", value: drive.rates.map { Format.rate($0.readBytes) } ?? "—", color: Palette.network)
                    StatPair(label: "写入", value: drive.rates.map { Format.rate($0.writtenBytes) } ?? "—", color: Palette.cpu)
                }
                KeyValueRow(label: "读 / 写 IOPS", value: drive.rates.map { String(format: "%.1f / %.1f", $0.reads, $0.writes) } ?? "—")
                KeyValueRow(label: "驱动累计读 / 写", value: "\(Format.bytes(drive.counters.readBytes)) / \(Format.bytes(drive.counters.writtenBytes))")
                if let health = drive.health {
                    healthRows(health)
                } else {
                    KeyValueRow(label: "S.M.A.R.T.", value: "暂无读数")
                }
            }
            if !metrics.volumes.isEmpty {
                SectionRule()
                DetailLabel(text: "已挂载卷", trailing: "可用 / 总容量 · 系统缓存")
                ForEach(metrics.volumes) { volume in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(volume.id == "/" ? "启动卷" : String(volume.id.dropFirst("/Volumes/".count)))
                                .lineLimit(1).truncationMode(.middle)
                            Text((volume.local ? "本地" : "网络") + " · " + volume.fileSystem.uppercased())
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(Format.bytes(volume.available)) / \(Format.bytes(volume.total))")
                            .monospacedDigit().layoutPriority(1)
                    }.font(.system(size: 12))
                }
            }
        }
    }

    @ViewBuilder private func healthRows(_ health: StorageHealth) -> some View {
        DetailLabel(text: "S.M.A.R.T. · " + (health.status == "Verified" ? "已验证" : health.status), trailing: "每 5 分钟更新")
        if let temperature = health.temperatureC { KeyValueRow(label: "盘温", value: String(format: "%.1f °C", temperature)) }
        if let wear = health.percentageUsed { KeyValueRow(label: "估算寿命已用", value: "\(wear)%") }
        if let spare = health.spare { KeyValueRow(label: "可用备用空间", value: "\(spare)%") }
        if let hours = health.hours { KeyValueRow(label: "通电时间", value: "\(hours) 小时") }
        if let cycles = health.powerCycles { KeyValueRow(label: "通电次数", value: "\(cycles)") }
        if let count = health.unsafeShutdowns { KeyValueRow(label: "非正常关机", value: "\(count)") }
        if let errors = health.mediaErrors { KeyValueRow(label: "介质错误", value: "\(errors)") }
    }
}
