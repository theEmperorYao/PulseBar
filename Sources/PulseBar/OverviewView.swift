import SwiftUI
import MonitorCore

struct SectionFrames: PreferenceKey {
    static var defaultValue: [MonitorSection: CGRect] = [:]
    static func reduce(value: inout [MonitorSection: CGRect], nextValue: () -> [MonitorSection: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct OverviewView: View {
    @ObservedObject var store: MonitorStore
    @State private var machine: MachineInfo?
    var toggleMachine: () -> Void
    var hover: (MonitorSection) -> Void
    var enter: (Bool) -> Void
    var click: (MonitorSection) -> Void
    var frames: ([MonitorSection: CGRect]) -> Void
    var menu: () -> Void
    var settings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Button(action: toggleMachine) {
                        HStack(spacing: 5) {
                            Text(machine?.shortModel ?? "系统概览")
                                .font(.system(size: 14, weight: .semibold)).lineLimit(1)
                            Image(systemName: store.machineExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(.primary)
                        .help(machine?.model ?? "设备信息")
                        .accessibilityHint(store.machineExpanded ? "收起设备信息" : "展开设备信息")
                    Button { store.isPinned.toggle() } label: {
                        Image(systemName: store.isPinned ? "pin.fill" : "pin")
                            .foregroundStyle(store.isPinned ? Palette.cpu : Color.secondary)
                    }.buttonStyle(.plain).help(store.isPinned ? "取消固定" : "固定面板")
                    Button(action: settings) { Image(systemName: "gearshape").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).help("打开设置 · ⌘,")
                    Button(action: menu) { Image(systemName: "ellipsis.circle").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).help("设置与退出")
                }.font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                if store.machineExpanded, let machine {
                    let processor = machine.processorDetail(
                        cpu: store.snapshot?.cpu.cores.count, gpu: store.gpu.coreCount)
                    Grid(alignment: .leading, verticalSpacing: 4) {
                        machineRow("机型", machine.model)
                        machineRow("型号标识", machine.identifier)
                        machineRow("处理器", processor.title, help: processor.help)
                        machineRow("系统版本", machine.system + " (" + machine.build + ")")
                    }.font(.system(size: 11)).padding(.top, 4)
                }
            }.padding(.horizontal, 16).frame(height: store.machineHeaderHeight)
                .task {
                    let info = await Task.detached(priority: .userInitiated) { MachineInfo.read() }.value
                    if !Task.isCancelled { machine = info }
                }
            SectionRule().padding(.horizontal, 16).padding(.bottom, 5)
            if store.overviewOverflows {
                ScrollView { rows }
            } else { rows }
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                Circle().fill(store.snapshot == nil ? .gray : .green).frame(width: 5, height: 5)
                Text(store.snapshot == nil ? "正在读取系统数据…" : "实时 · \(store.display.seconds) 秒更新")
                Spacer()
                Text(store.overviewOverflows ? "滚动查看全部" : style.wheel ? "上下滑动切换" : "点击查看详情").foregroundStyle(.tertiary)
            }.font(.system(size: 10)).foregroundStyle(.secondary)
                .padding(.horizontal, 16).padding(.bottom, 11)
        }
        .coordinateSpace(name: "overview")
        .onPreferenceChange(SectionFrames.self, perform: frames)
        .onHover(perform: enter)
    }

    private func machineRow(_ label: String, _ value: String, help: String? = nil) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).lineLimit(1).help(help ?? value)
        }
    }

    private var rows: some View {
        VStack(spacing: 1) {
            ForEach(store.visibleSections) { section in
                row(section).background(GeometryReader { proxy in
                    Color.clear.preference(key: SectionFrames.self, value: [section: proxy.frame(in: .named("overview"))])
                })
            }
        }.padding(.horizontal, 7)
    }

    private var style: StudioOptions { store.style }

    private func showsDivider(after section: MonitorSection) -> Bool {
        let sections = store.visibleSections
        guard section != store.activeSection, let index = sections.firstIndex(of: section),
              index + 1 < sections.count else { return false }
        return sections[index + 1] != store.activeSection
    }

    func row(_ section: MonitorSection) -> some View {
        Button { click(section) } label: {
            HStack(spacing: 9) {
                if style.showIcons {
                    Image(systemName: section.symbol)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(section.color)
                        .frame(width: 28, height: 28)
                        .background(section.color.opacity(store.activeSection == section ? 0.17 : 0.09),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        Text(section.title).font(.system(size: 12, weight: .semibold))
                        Spacer()
                        if section == .disk {
                            Text("\(store.shownVolumes.count) 卷 · " + store.display.diskOptions.reading.rawValue)
                                .lineLimit(1).truncationMode(.middle).font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        if section == .cpu {
                            Text(cpuAccessory).font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    OverviewReading(store: store, section: section, click: click)
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 5)
            .frame(minHeight: section == .network ? 59 : 53)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(store.activeSection == section ? section.color.opacity(0.095) : .clear))
            .overlay(alignment: .leading) {
                if store.activeSection == section {
                    Capsule().fill(section.color).frame(width: 2.5, height: 22).padding(.leading, 1)
                }
            }
            .overlay(alignment: .bottom) {
                if style.dividers && showsDivider(after: section) { SectionRule().padding(.leading, style.showIcons ? 46 : 9).padding(.trailing, 10) }
            }
        }.buttonStyle(.plain)
            .onHover { inside in if inside { hover(section) } }
            .accessibilityLabel("\(section.title)，悬停查看详情，点击打开详情")
            .accessibilityValue(section == .disk ? store.shownVolumes.map { store.display.volumeName($0) + " " + store.display.volumeValue($0) }.joined(separator: "，") : (store.activeSection == section ? "当前模块" : ""))
    }

    private var cpuAccessory: String {
        switch style.cpuAccessory {
        case "GPU": return store.gpu.utilization.map { "GPU " + Format.percent($0) } ?? ""
        case "温度": return store.sensors.cpuTemperature.map(style.temperature) ?? "—"
        case "芯片功耗": return store.snapshot?.chip.watts["Chip"].map { String(format: "%.1f W", $0) } ?? "—"
        default: return ""
        }
    }
}

struct OverviewReading: View {
    @ObservedObject var store: MonitorStore
    let section: MonitorSection
    var click: ((MonitorSection) -> Void)? = nil
    private var style: StudioOptions { store.style }

    private func cpuText(_ cpu: CPUReading) -> String {
        switch style.cpuMetric {
        case "用户 / 系统": return Format.percent(cpu.user) + " / " + Format.percent(cpu.system)
        case "1 分钟负载": return cpu.loadAverage.first.map { String(format: "%.2f", $0) } ?? "—"
        case "GPU 占用": return store.gpu.utilization.map { Format.percent($0) } ?? "—"
        default: return Format.percent(cpu.usage)
        }
    }

    private func memoryText(_ m: MemoryReading) -> String {
        switch style.memoryMetric {
        case "剩余容量": return "剩余 " + Format.bytes(m.total - min(m.total, m.used))
        case "使用比例": return Format.percent(Double(m.used) * 100 / Double(max(1, m.total)))
        case "交换空间": return "Swap " + Format.bytes(m.swapUsed)
        default: return Format.bytes(m.used) + " / " + Format.bytes(m.total)
        }
    }

    private var fanText: String {
        let fans = store.sensors.fans.map(\.value)
        if style.fanSummary == "隐藏" { return "" }
        guard !fans.isEmpty else { return "暂无风扇数据" }
        let numbers = style.fanSummary == "最高转速" ? [fans.max() ?? 0] : fans
        return numbers.map { String(format: "%.0f", $0) }.joined(separator: " / ") + " rpm"
    }

    private func batteryText(_ s: SystemSnapshot, _ b: BatteryReading) -> String {
        switch style.batteryMetric {
        case "整机功耗": return s.power.systemWatts.map { String(format: "%.1f W", $0) } ?? "—"
        case "健康度": return s.power.nominalPercent.map { "健康 " + Format.percent($0) } ?? "—"
        case "剩余时间": return (s.power.minutesToFull ?? s.power.minutesToEmpty).map { "\($0) 分钟" } ?? "—"
        default: return b.isCharging ? "正在充电" : b.onACPower ? "已接电源" : "使用电池"
        }
    }

    var body: some View {
        if let s = store.snapshot {
            switch section {
            case .cpu:
                HStack {
                    Text(cpuText(s.cpu)).font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.68)
                    Spacer()
                    if style.cpuGraph {
                        Sparkline(values: style.cpuMetric == "GPU 占用" ? store.gpuHistory : store.cpuHistory)
                            .frame(width: style.cpuMetric == "用户 / 系统" ? 70 : 96, height: 19).accessibilityHidden(true)
                    }
                }
            case .memory:
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text(memoryText(s.memory)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                        if style.memoryPressure { Text("压力 " + s.memory.pressure).font(.system(size: 10)).foregroundStyle(s.memory.pressure == "低" ? Color.green : .orange) }
                    }.font(.system(size: 11))
                    CapacityBar(fraction: Double(s.memory.used) / Double(max(1, s.memory.total)), color: Palette.memory)
                }
            case .network:
                VStack(spacing: 4) {
                    ForEach([style.uploadFirst, !style.uploadFirst], id: \.self) { upload in
                        let value = upload ? store.overviewSpeeds.up : store.overviewSpeeds.down
                        let color = upload ? Palette.cpu : Palette.network
                        HStack {
                            Text((upload ? "↑ " : "↓ ") + style.speed(value)).foregroundStyle(color)
                            Spacer()
                            if !style.interface.isEmpty {
                                Text(style.interface).font(.caption2).foregroundStyle(.secondary)
                            } else if style.networkGraph {
                                Sparkline(values: upload ? store.uploadHistory : store.downloadHistory, color: color, maximum: nil, filled: true, lineWidth: 1.2)
                                    .frame(width: 96, height: 13).accessibilityHidden(true)
                            }
                        }.frame(height: 13)
                    }
                }.font(.system(size: 11, weight: .medium, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            case .disk:
                VStack(spacing: 0) {
                    ForEach(store.shownVolumes) { v in
                        volumeRow(v)
                    }
                    if store.shownVolumes.isEmpty { Text("暂无已挂载卷").font(.caption) }
                }
            case .system:
                HStack {
                    Text(store.primaryTemperature.map(style.temperature) ?? "—").font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
                    Spacer()
                    Text(fanText).font(.system(size: 10)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(.secondary)
                }
            case .developer:
                HStack {
                    Text(store.developerTabs.prefix(4).map(\.title).joined(separator: " · ")).font(.system(size: 10)).lineLimit(1)
                    Spacer()
                    if !store.devFeed.alerts.isEmpty {
                        Label(String(store.devFeed.alerts.count), systemImage: "exclamationmark.triangle")
                            .font(.system(size: 10)).foregroundStyle(.orange)
                    }
                }.foregroundStyle(.secondary)
            case .battery:
                HStack {
                    if let b = s.battery {
                        Text(Format.percent(b.percent)).font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit()
                        Spacer()
                        Text(batteryText(s,b)).font(.system(size: 10)).foregroundStyle(.secondary)
                    } else { Text("未检测到电池").font(.system(size: 11)).foregroundStyle(.secondary) }
                }
            }
        } else { Text("—").font(.system(size: 17)).foregroundStyle(.secondary) }
    }

    private func volumeRow(_ v: MountedVolume) -> some View {
        let warning = store.display.lowSpace(v)
        let highlighted = click != nil && store.activeSection == .disk && store.hoveredVolumeID == v.id
        return VStack(spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: v.symbol)
                    .foregroundStyle(highlighted ? Palette.cpu : Color.secondary)
                Text(store.display.volumeName(v)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                Text(store.display.volumeValue(v)).monospacedDigit().layoutPriority(1)
                    .foregroundStyle(warning ? Color.orange : Color.primary)
            }.font(.system(size: 11, weight: .medium))
            if store.display.diskOptions.showBars {
                CapacityBar(fraction: v.fraction, color: warning ? .orange : highlighted ? Palette.cpu : Palette.network)
            }
        }.frame(height: 32).contentShape(Rectangle())
            .onHover { inside in
                if inside, click != nil, style.hover, store.hoveredVolumeID != v.id { store.hoveredVolumeID = v.id }
            }
            .simultaneousGesture(TapGesture().onEnded {
                if click != nil { store.hoveredVolumeID = v.id }
            })
    }
}
