import AppKit
import SwiftUI
import MonitorCore

struct DetailView: View {
    @ObservedObject var store: MonitorStore
    @StateObject private var networkModel = NetworkPanelModel()
    var enter: (Bool) -> Void
    var close: () -> Void
    var action: (ProcessAction, ProcessReading) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: store.activeSection.symbol).font(.system(size: 20, weight: .light)).foregroundStyle(store.activeSection.color)
                VStack(alignment: .leading, spacing: 4) {
                    Text(store.activeSection.title).font(.system(size: 17, weight: .semibold))
                    Text(subtitle).font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Spacer()
                Button { store.isPinned.toggle() } label: { Image(systemName: store.isPinned ? "pin.fill" : "pin") }
                    .foregroundStyle(store.isPinned ? Palette.cpu : Color.secondary).help(store.isPinned ? "取消固定" : "固定面板")
                Button(action: close) { Image(systemName: "xmark").font(.system(size: 11)) }.foregroundStyle(.secondary).help("关闭面板 · Esc")
            }.buttonStyle(.plain).padding(14)
            SectionRule().padding(.horizontal, 14)
            if store.activeSection == .cpu {
                Picker("CPU 详情", selection: $store.cpuTab) {
                    ForEach(CPUTab.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                .padding(.horizontal, 14).padding(.top, 14)
            } else if store.activeSection == .developer {
                DeveloperTabsView(store: store).padding(.horizontal, 14).padding(.top, 14)
            } else if store.activeSection == .network {
                Picker("网络详情", selection: $store.networkTab) {
                    ForEach(NetworkTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                    .padding(.horizontal, 14).padding(.top, 14)
            }
            ScrollViewReader { proxy in
              ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id("detail-top")
                    VStack(alignment: .leading, spacing: 12) {
                        switch store.activeSection {
                        case .cpu: CPUDetailView(store: store, action: action)
                        case .memory: memory
                        case .network: NetworkPanel(store: store, model: networkModel)
                        case .disk: disk
                        case .system: sensors
                        case .battery: battery
                        case .developer: DeveloperPanel(store: store, action: action)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, [.cpu, .network, .developer].contains(store.activeSection) ? 12 : 26)
                    .padding(.bottom, 14)
                }.frame(maxWidth: .infinity, alignment: .leading)
              }
              .onChange(of: store.activeSection) { _, _ in proxy.scrollTo("detail-top", anchor: .top) }
              .onChange(of: store.developerTab) { _, _ in proxy.scrollTo("detail-top", anchor: .top) }
              .onChange(of: store.networkTab) { _, _ in proxy.scrollTo("detail-top", anchor: .top) }
              .onChange(of: store.cpuTab) { _, _ in proxy.scrollTo("detail-top", anchor: .top) }
            }
            HStack(spacing: 5) {
                Circle().fill(.green).frame(width: 4, height: 4)
                Text(store.isPinned ? "已固定 · 悬停仍可切换模块" : "悬停查看 · 点击图钉固定")
                Spacer()
                Text(store.activeSection == .developer ? "按需采集" : "1 秒刷新")
            }.font(.system(size: 9)).foregroundStyle(.tertiary).padding(.horizontal, 14).padding(.vertical, 8)
        }
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .onHover(perform: enter)
    }

    private var subtitle: String {
        switch store.activeSection {
        case .cpu: return "\(store.snapshot?.cpu.cores.count ?? 0) 个逻辑核心 · \(topology(store.snapshot?.cpu ?? .empty))"
        case .memory: return "物理内存与内存压力"
        case .network: return "主网络接口 · 出口与收发记录"
        case .disk: return "数据卷 · 物理盘活动与健康"
        case .system: return "温度 · 风扇 · 功耗"
        case .developer: return "本地开发环境 · 资源与诊断"
        case .battery: return "电池与供电状态"
        }
    }

    @ViewBuilder private var memory: some View {
        if let m = store.snapshot?.memory {
            HStack {
                StatPair(label: "已使用", value: Format.bytes(m.used), color: Palette.memory)
                StatPair(label: "物理内存", value: Format.bytes(m.total))
            }
            MemoryComposition(memory: m)
            HistoryChart(store: store, choices: [
                .init("memory", "已用内存", unit: " GiB"), .init("wired", "有线内存", unit: " GiB"),
                .init("compressed", "已压缩", unit: " GiB"), .init("swap", "交换空间", unit: " GiB")
            ], color: Palette.memory)
            SectionRule()
            HStack { DetailLabel(text: "内存压力"); Text(m.pressure).font(.system(size: 12, weight: .medium)).foregroundStyle(m.pressure.contains("高") || m.pressure.contains("严重") ? .orange : .green) }
            KeyValueRow(label: "有线内存", value: Format.bytes(m.wired))
            KeyValueRow(label: "已压缩", value: Format.bytes(m.compressed))
            KeyValueRow(label: "缓存文件", value: Format.bytes(m.cached))
            if let vm = m.details {
                KeyValueRow(label: "应用内存", value: Format.bytes(vm.app))
                KeyValueRow(label: "交换空间 · 已用 / 总量", value: vm.swapTotal.map { Format.bytes(m.swapUsed) + " / " + Format.bytes($0) } ?? "—")
                DisclosureGroup("内存分页与回收") {
                    VStack(spacing: 6) {
                        KeyValueRow(label: "活跃 / 非活跃", value: Format.bytes(vm.active) + " / " + Format.bytes(vm.inactive))
                        KeyValueRow(label: "空闲（含预读）", value: Format.bytes(vm.free))
                        KeyValueRow(label: "预读 / 可清除", value: Format.bytes(vm.speculative) + " / " + Format.bytes(vm.purgeable))
                        DetailLabel(text: "开机累计", trailing: "页")
                        KeyValueRow(label: "换页读入 / 写出", value: "\(vm.pageins) / \(vm.pageouts)")
                        KeyValueRow(label: "交换读入 / 写出", value: "\(vm.swapins) / \(vm.swapouts)")
                        KeyValueRow(label: "压缩 / 解压", value: "\(vm.compressions) / \(vm.decompressions)")
                    }.padding(.top, 6)
                }.font(.system(size: 11))
            }
            SectionRule()
            DetailLabel(text: "占用较高的进程")
            ForEach(store.topMemoryProcesses.indices, id: \.self) { index in
                if let p = store.topMemoryProcesses[index] {
                    Button {
                        store.showProcesses()
                        store.sortByMemory = true
                        store.selectProcess(p)
                    } label: {
                        HStack { ProcessGlyph(process: p); Text(p.name).lineLimit(1); Spacer(); Text(Format.bytes(p.residentBytes)).monospacedDigit() }.font(.system(size: 11)).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .lineLimit(1).frame(height: 16)
                } else {
                    Color.clear.frame(height: 16).accessibilityHidden(true)
                }
            }
            Text("压力状态来自 macOS；已用内存包含有线和压缩内存，缓存不应重复相加。")
                .font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var disk: some View {
        if let d = store.snapshot?.disk {
            HStack {
                StatPair(label: "已使用", value: Format.bytes(d.total - min(d.total, d.available)))
                StatPair(label: "可用", value: Format.bytes(d.available), color: Palette.network)
            }
            CapacityBar(fraction: 1 - Double(d.available) / Double(max(1, d.total)), color: Palette.cpu).padding(.vertical, 7)
            HistoryChart(store: store, choices: [
                .init("read", "物理盘读", unit: "B/s", secondary: "write", other: "写"),
                .init("reads", "读 IOPS", unit: " IOPS", secondary: "writes", other: "写"),
                .init("disk", "可用容量", unit: " GiB")
            ], color: Palette.network)
            KeyValueRow(label: "总容量", value: Format.bytes(d.total))
            KeyValueRow(label: "使用比例", value: Format.percent((1 - Double(d.available) / Double(max(1, d.total))) * 100, decimals: 1))
            SectionRule()
            Text("容量来自本机数据卷。APFS 共享空间、可清理内容与 Finder 的显示口径可能不同。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            if let snapshot = store.snapshot { StorageMetricsView(metrics: snapshot.storage) }
            Button("在 Finder 中打开个人文件夹 ↗") { NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser) }
                .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Palette.cpu)
        }
    }

    private var sensorCharts: [ChartMetric] {
        let values = store.sensors.fans + store.sensors.electrical + store.sensors.temperatures
        return [ChartMetric("temperature", "CPU 均温", unit: "°C")] + values.map {
            ChartMetric("sensor." + $0.id, $0.name, unit: " " + $0.unit)
        }
    }

    private var sensors: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                StatPair(label: "CPU 传感器均值", value: store.sensors.cpuTemperature.map { String(format: "%.1f°C", $0) } ?? "—", color: .orange)
                StatPair(label: "系统热状态", value: Format.thermal)
            }
            HistoryChart(store: store, choices: sensorCharts, color: .orange)
            SectionRule()
            DetailLabel(text: "风扇", trailing: "\(store.sensors.fans.count) 个")
            if store.sensors.fans.isEmpty {
                Text("未检测到可读取的风扇").font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                ForEach(store.sensors.fans) { fan in
                    HStack {
                        Image(systemName: "fan").foregroundStyle(.secondary)
                        Text(fan.name)
                        if fan.value == 0 { Text("停转").font(.system(size: 9)).foregroundStyle(.secondary) }
                        Spacer()
                        Text(String(format: "%.0f rpm", fan.value)).monospacedDigit().fontWeight(.medium)
                    }.font(.system(size: 13)).padding(.vertical, 5)
                }
            }
            SectionRule()
            FanControlView(client: store.fanControl)
            if let snapshot = store.snapshot {
                ChipPowerView(metrics: snapshot.chip, electrical: store.sensors.electrical)
            }
            ForEach(["CPU", "GPU", "内存", "电池", "机身"], id: \.self) { category in
                let readings = store.sensors.temperatures.filter { $0.category == category }
                if !readings.isEmpty {
                    SectionRule()
                    DetailLabel(text: category + " 温度")
                    ForEach(readings) { sensor in
                        HStack {
                            Text(sensor.name).font(.system(size: 11))
                            Text(sensor.id).font(.system(size: 9, design: .monospaced)).foregroundStyle(.tertiary)
                            Spacer()
                            Text(String(format: "%.1f°C", sensor.value)).font(.system(size: 12, design: .rounded)).monospacedDigit()
                        }
                    }
                }
            }
            Text("温度传感器编号与系统逻辑核心编号不一定对应。风扇 0 rpm 表示当前停转。")
                .font(.system(size: 10)).foregroundStyle(.secondary)
            HStack { Text(store.sensors.source); Spacer(); Text(store.sensors.status) }.font(.system(size: 9)).foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder private var battery: some View {
        if let b = store.snapshot?.battery {
            StatPair(label: "当前电量", value: Format.percent(b.percent), color: .green)
            CapacityBar(fraction: b.percent / 100, color: .green).padding(.vertical, 9)
            HistoryChart(store: store, choices: [
                .init("battery", "电量"), .init("power", "整机功率", unit: " W"),
                .init("health", "电池健康度"), .init("cycles", "循环次数", unit: " 次")
            ], color: Palette.network)
            KeyValueRow(label: "电源", value: b.onACPower ? "电源适配器" : "电池")
            KeyValueRow(label: "充电状态", value: b.isCharging ? "正在充电" : b.onACPower ? "已连接，未充电" : "正在放电")
            KeyValueRow(label: "低电量模式", value: ProcessInfo.processInfo.isLowPowerModeEnabled ? "已开启" : "未开启")
            SectionRule()
            Button("打开电池设置 ↗") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.battery") { NSWorkspace.shared.open(url) }
            }.buttonStyle(.plain).foregroundStyle(Palette.cpu).font(.system(size: 11))
        } else { Text("这台 Mac 没有可读取的内置电池。").font(.system(size: 12)).foregroundStyle(.secondary) }
        if let snapshot = store.snapshot { PowerMetricsView(metrics: snapshot.power) }
    }
}
