import SwiftUI
import MonitorCore

struct SectionFrames: PreferenceKey {
    static var defaultValue: [MonitorSection: CGRect] = [:]
    static func reduce(value: inout [MonitorSection: CGRect], nextValue: () -> [MonitorSection: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private enum RowContent: Equatable {
    case waiting, live(Date), memory(UInt64, UInt64, String), disk(UInt64, UInt64)
    case battery(Double?, Bool?, Bool?), developer(Int, [DeveloperTab]), system(Double?, [Double], String)
}

private struct OverviewRow<Content: View>: View, Equatable {
    let data: RowContent
    let active, divider: Bool
    let content: () -> Content

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.data == rhs.data && lhs.active == rhs.active && lhs.divider == rhs.divider
    }
    var body: some View { content() }
}

struct OverviewView: View {
    @ObservedObject var store: MonitorStore
    var hover: (MonitorSection) -> Void
    var enter: (Bool) -> Void
    var click: (MonitorSection) -> Void
    var frames: ([MonitorSection: CGRect]) -> Void
    var menu: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("系统概览").font(.system(size: 17, weight: .semibold))
                    Text("PulseBar · \(store.snapshot?.cpu.cores.count ?? 0) 核 Mac")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button { store.isPinned.toggle() } label: {
                    Image(systemName: store.isPinned ? "pin.fill" : "pin")
                        .foregroundStyle(store.isPinned ? Palette.cpu : Color.secondary)
                }.buttonStyle(.plain).help(store.isPinned ? "取消固定" : "固定面板")
                Button(action: menu) { Image(systemName: "ellipsis.circle").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help("设置与退出")
            }.padding(.horizontal, 15).padding(.top, 16).padding(.bottom, 12)
            VStack(spacing: 1) {
                ForEach(store.visibleSections) { section in
                    OverviewRow(data: data(section), active: section == store.activeSection,
                                divider: showsDivider(after: section)) { row(section) }.equatable().background(GeometryReader { proxy in
                        Color.clear.preference(key: SectionFrames.self, value: [section: proxy.frame(in: .named("overview"))])
                    })
                }
            }.padding(.horizontal, 7)
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                Circle().fill(store.snapshot == nil ? .gray : .green).frame(width: 5, height: 5)
                Text(store.snapshot == nil ? "正在读取系统数据…" : "实时 · 每秒更新")
                Spacer()
                Text("悬停 · 上下滑动切换").foregroundStyle(.tertiary)
            }.font(.system(size: 9)).foregroundStyle(.secondary).padding(.horizontal, 15).padding(.bottom, 10)
        }
        .coordinateSpace(name: "overview")
        .onPreferenceChange(SectionFrames.self, perform: frames)
        .onHover(perform: enter)
    }

    private func data(_ section: MonitorSection) -> RowContent {
        guard let s = store.snapshot else { return .waiting }
        switch section {
        case .cpu, .network: return .live(s.timestamp)
        case .memory: return .memory(s.memory.used, s.memory.total, s.memory.pressure)
        case .disk: return .disk(s.disk.available, s.disk.total)
        case .system: return .system(store.sensors.cpuTemperature, store.sensors.fans.map(\.value),
                                     store.sensors.cpuTemperature == nil ? Format.thermal : "")
        case .developer: return .developer(store.devFeed.alerts.count, store.developerTabs)
        case .battery: return .battery(s.battery?.percent, s.battery?.isCharging, s.battery?.onACPower)
        }
    }

    private func showsDivider(after section: MonitorSection) -> Bool {
        let sections = store.visibleSections
        guard section != store.activeSection, let index = sections.firstIndex(of: section),
              index + 1 < sections.count else { return false }
        return sections[index + 1] != store.activeSection
    }

    private func row(_ section: MonitorSection) -> some View {
        Button { click(section) } label: {
            HStack(spacing: 9) {
                Image(systemName: section.symbol).font(.system(size: 18, weight: .light))
                    .foregroundStyle(store.activeSection == section ? section.color : Color.secondary).frame(width: 23)
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(section.title).font(.system(size: 12, weight: .semibold))
                        Spacer()
                        if section == .cpu, let usage = store.gpu.utilization {
                            Text("GPU " + Format.percent(usage)).font(.system(size: 9)).foregroundStyle(.secondary)
                        }
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium)).foregroundStyle(section.color).opacity(store.activeSection == section ? 1 : 0)
                    }
                    summary(section)
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 5)
            .frame(minHeight: section == .network ? 59 : 53)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(store.activeSection == section ? section.color.opacity(0.095) : .clear))
            .overlay(alignment: .bottom) {
                if showsDivider(after: section) { SectionRule().padding(.leading, 49).padding(.trailing, 10) }
            }
        }.buttonStyle(.plain)
            .onHover { inside in if inside { hover(section) } }
            .accessibilityLabel("\(section.title)，悬停查看详情，点击打开详情")
            .accessibilityValue(store.activeSection == section ? "当前模块" : "")
    }

    @ViewBuilder private func summary(_ section: MonitorSection) -> some View {
        if let s = store.snapshot {
            switch section {
            case .cpu:
                HStack {
                    Text(Format.percent(s.cpu.usage)).font(.system(size: 19, weight: .semibold, design: .rounded)).monospacedDigit()
                    Spacer()
                    Sparkline(values: store.cpuHistory).frame(width: 94, height: 20).accessibilityHidden(true)
                }
            case .memory:
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("\(Format.bytes(s.memory.used)) / \(Format.bytes(s.memory.total))").monospacedDigit()
                        Spacer(minLength: 0)
                        Text(s.memory.pressure).font(.system(size: 9)).foregroundStyle(.green)
                    }.font(.system(size: 11))
                    CapacityBar(fraction: Double(s.memory.used) / Double(max(1, s.memory.total)), color: Palette.memory)
                }
            case .network:
                VStack(spacing: 4) {
                    HStack {
                        Text("↓ " + Format.rate(s.network.downloadBytesPerSecond)).foregroundStyle(Palette.network)
                        Spacer()
                        Sparkline(values: store.downloadHistory, color: Palette.network, maximum: nil, filled: false).frame(width: 56, height: 13).accessibilityHidden(true)
                    }
                    HStack {
                        Text("↑ " + Format.rate(s.network.uploadBytesPerSecond)).foregroundStyle(Palette.cpu)
                        Spacer()
                        Sparkline(values: store.uploadHistory, maximum: nil, filled: false).frame(width: 56, height: 13).accessibilityHidden(true)
                    }
                }.font(.system(size: 10, design: .monospaced))
            case .disk:
                VStack(alignment: .leading, spacing: 7) {
                    Text("\(Format.bytes(s.disk.total - min(s.disk.available, s.disk.total))) / \(Format.bytes(s.disk.total))").font(.system(size: 12)).monospacedDigit()
                    CapacityBar(fraction: 1 - Double(s.disk.available) / Double(max(1, s.disk.total)), color: section.color)
                }
            case .system:
                HStack {
                    Text(store.sensors.cpuTemperature.map { String(format: "%.1f°C", $0) } ?? Format.thermal).font(.system(size: 13, weight: .medium)).monospacedDigit()
                    Spacer()
                    Text(store.sensors.fans.isEmpty ? "查看传感器" : store.sensors.fans.map { String(format: "%.0f", $0.value) }.joined(separator: " / ") + " rpm").font(.system(size: 9)).foregroundStyle(.secondary)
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
                        Text(Format.percent(b.percent)).font(.system(size: 18, weight: .medium, design: .rounded)).monospacedDigit()
                        Spacer()
                        Text(b.isCharging ? "正在充电" : b.onACPower ? "已接电源" : "使用电池").font(.system(size: 10)).foregroundStyle(.secondary)
                    } else { Text("未检测到电池").font(.system(size: 11)).foregroundStyle(.secondary) }
                }
            }
        } else { Text("—").font(.system(size: 17)).foregroundStyle(.secondary) }
    }
}
