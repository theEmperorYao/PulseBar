import SwiftUI
import MonitorCore

struct StorageMetricsView: View {
    @ObservedObject var store: MonitorStore
    let volume: MountedVolume
    let metrics: StorageMetrics
    private var options: DiskOptions { store.display.diskOptions }
    private var drive: StorageDrive? { metrics.drives.first { $0.id == volume.physicalID } }

    private var charts: [ChartMetric] {
        guard let key = volume.historyKey else { return [] }
        var result = [ChartMetric(key, "本卷可用空间", unit: " GiB")]
        if drive != nil {
            result.append(ChartMetric(key + ".read", "物理盘读", unit: "B/s", secondary: key + ".write", other: "写"))
            result.append(ChartMetric(key + ".reads", "物理盘读 IOPS", unit: " IOPS", secondary: key + ".writes", other: "写"))
        }
        return result
    }

    var body: some View {
        let warning = store.display.lowSpace(volume)
        HStack(spacing: 8) {
            Image(systemName: volume.symbol).foregroundStyle(.secondary)
            Text(store.display.volumeName(volume)).font(.headline).lineLimit(1).truncationMode(.middle)
            if volume.id == store.selectedVolume?.id {
                Image(systemName: "star.fill").font(.caption).foregroundStyle(Palette.cpu).help("主显示盘")
            }
            Spacer()
            Text(warning ? "剩余空间不足" : "已用 " + Format.percent(volume.fraction * 100, decimals: 1))
                .foregroundStyle(warning ? Color.orange : .secondary).font(.caption).layoutPriority(1)
        }
        HStack {
            StatPair(label: "可用", value: options.capacity(volume.available), color: warning ? .orange : Palette.network)
            StatPair(label: "已使用", value: options.capacity(volume.total - min(volume.total, volume.available)))
            StatPair(label: "总容量", value: options.capacity(volume.total))
        }
        if options.showBars { CapacityBar(fraction: volume.fraction, color: warning ? .orange : Palette.network) }
        HStack {
            Text(volume.id).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).help(volume.id)
            Spacer()
            Button("复制路径") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(volume.id, forType: .string)
            }
            Button("打开 Finder ↗") {
                NSWorkspace.shared.open(URL(fileURLWithPath: volume.id, isDirectory: true))
            }
            if volume.local && volume.internalDevice == false && volume.uuid != nil {
                Button("推出…", action: confirmEject)
            }
        }.font(.caption).controlSize(.small)
        if let drive {
            let siblings = metrics.volumes.filter { $0.physicalID == drive.id }
            SectionRule()
            DetailLabel(text: drive.name, trailing: drive.device)
            HStack {
                StatPair(label: "物理盘读取", value: drive.rates.map { Format.rate($0.readBytes) } ?? "—", color: Palette.network)
                StatPair(label: "物理盘写入", value: drive.rates.map { Format.rate($0.writtenBytes) } ?? "—", color: Palette.cpu)
            }
            if siblings.count > 1 {
                Text("此物理盘上的 \(siblings.count) 个卷共享读写统计，容量按卷显示。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if !store.style.hideCharts.contains(.disk) {
            if charts.isEmpty {
                Text("缺少本地卷 UUID，无法区分历史记录。").font(.caption).foregroundStyle(.secondary)
            } else {
                HistoryChart(store: store, choices: charts, color: Palette.network)
            }
        }
        if let drive {
            KeyValueRow(label: "读 / 写 IOPS", value: drive.rates.map { String(format: "%.1f / %.1f", $0.reads, $0.writes) } ?? "—")
            KeyValueRow(label: "驱动累计读 / 写", value: "\(Format.capacity(drive.counters.readBytes)) / \(Format.capacity(drive.counters.writtenBytes))")
            SectionRule()
            if let health = drive.health {
                healthRows(health)
            } else {
                KeyValueRow(label: "S.M.A.R.T.", value: "暂无读数")
            }
            let siblings = store.shownVolumes.filter { $0.physicalID == drive.id && $0.id != volume.id }
            if !siblings.isEmpty {
                SectionRule()
                DetailLabel(text: "同盘其他卷", trailing: "剩余空间")
                ForEach(siblings) { sibling in
                    KeyValueRow(label: store.display.volumeName(sibling), value: options.capacity(sibling.available))
                }
            }
        } else {
            Text(volume.local ? "暂时无法读取此卷所属的物理盘数据。" : "网络卷使用系统缓存，无法获取远端物理盘健康信息。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func confirmEject() {
        guard let uuid = volume.uuid, volume.internalDevice == false, volume.local else { return }
        let alert = NSAlert()
        alert.messageText = "推出“\(volume.name)”所在设备？"
        alert.informativeText = "同一设备上的其他卷也可能被卸载。请先结束正在运行的备份、文件传输和相关应用。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "安全推出")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        let url = URL(fileURLWithPath: volume.id, isDirectory: true)
        do {
            // A reconnect can assign the same mount point to another volume
            // while the confirmation dialog is open. Fail closed on mismatch.
            let fields = try url.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeIsInternalKey])
            guard fields.volumeIsInternal == false,
                  fields.volumeUUIDString?.caseInsensitiveCompare(uuid) == .orderedSame else {
                let error = NSAlert()
                error.messageText = "未能确认原外接卷，已取消推出"
                error.runModal()
                return
            }
            try NSWorkspace.shared.unmountAndEjectDevice(at: url)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @ViewBuilder private func healthRows(_ health: StorageHealth) -> some View {
        DetailLabel(text: "S.M.A.R.T. · " + (health.status == "Verified" ? "已验证" : health.status), trailing: "每 5 分钟更新")
        if let temperature = health.temperatureC { KeyValueRow(label: "盘温", value: store.style.temperature(temperature)) }
        if let wear = health.percentageUsed { KeyValueRow(label: "估算寿命已用", value: "\(wear)%") }
        if let spare = health.spare { KeyValueRow(label: "可用备用空间", value: "\(spare)%") }
        if let hours = health.hours { KeyValueRow(label: "通电时间", value: "\(hours) 小时") }
        if let cycles = health.powerCycles { KeyValueRow(label: "通电次数", value: "\(cycles)") }
        if let count = health.unsafeShutdowns { KeyValueRow(label: "非正常关机", value: "\(count)") }
        if let errors = health.mediaErrors { KeyValueRow(label: "介质错误", value: "\(errors)") }
    }
}
