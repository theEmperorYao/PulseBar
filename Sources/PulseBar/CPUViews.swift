import SwiftUI
import MonitorCore

func coreLabel(_ core: CoreReading) -> String {
    switch core.kind {
    case .performance: return "P · \(core.id + 1)"
    case .efficiency: return "E · \(core.id + 1)"
    case .unknown: return "核心 \(core.id + 1)"
    }
}

func topology(_ cpu: CPUReading) -> String {
    if cpu.performanceCoreCount + cpu.efficiencyCoreCount > 0 { return "\(cpu.performanceCoreCount) 性能 + \(cpu.efficiencyCoreCount) 能效" }
    return "\(cpu.cores.count) 个逻辑核心"
}

struct CPUDetailView: View {
    @ObservedObject var store: MonitorStore
    var action: (ProcessAction, ProcessReading) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let cpu = store.snapshot?.cpu {
                Group {
                    switch store.cpuTab {
                    case .overview: overview(cpu)
                    case .cores: CoreDetailView(store: store, cpu: cpu)
                    case .energy: EnergyPanel(store: store)
                    case .gpu: GPUDetailView(store: store)
                    case .processes: ProcessDetailView(store: store, action: action)
                    }
                }
            } else { ProgressView("正在读取 CPU 数据…").frame(maxWidth: .infinity, minHeight: 200) }
        }
    }

    private func overview(_ cpu: CPUReading) -> some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            HStack {
                StatPair(label: "总使用率", value: Format.percent(cpu.usage, decimals: 1), color: Palette.cpu)
                StatPair(label: "用户", value: Format.percent(cpu.user, decimals: 1))
                StatPair(label: "系统", value: Format.percent(cpu.system, decimals: 1))
            }.padding(.top, 3)
            if let chip = store.snapshot?.chip { TierBars(chip: chip) }
            HistoryChart(store: store, choices: [
                .init("cpu", "总使用率", secondary: "system", other: "系统"),
                .init("user", "用户占用"),
                .init("cpu", "CPU", secondary: "gpu", other: "GPU"),
                .init("active.P", "性能核活跃", secondary: "active.E", other: "能效核"),
                .init("scaled.P", "性能核加权", secondary: "scaled.E", other: "能效核"),
                .init("freq.P", "性能核频率", unit: " MHz", secondary: "freq.E", other: "能效核"),
                .init("load.0", "1 分钟负载", unit: ""),
                .init("load.1", "5 分钟负载", unit: ""),
                .init("load.2", "15 分钟负载", unit: "")
            ])
            SectionRule()
            HStack {
                DetailLabel(text: "逻辑核心", trailing: topology(cpu))
                Button("查看每核 →") { store.cpuTab = .cores }.buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(Palette.cpu)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 5), spacing: 7) {
                ForEach(cpu.cores.filter { core in
                    switch store.style.coreFilter {
                    case "性能核": return core.kind == .performance
                    case "能效核": return core.kind == .efficiency
                    default: return true
                    }
                }) { core in
                    Button {
                        store.selectedCore = core.id
                        store.cpuTab = .cores
                    } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(coreLabel(core)).font(.system(size: 9)).foregroundStyle(.secondary)
                            Text(Format.percent(core.usage)).font(.system(size: 15, weight: .medium, design: .rounded)).monospacedDigit()
                            CapacityBar(fraction: core.usage / 100, color: store.style.coreColors && core.kind == .efficiency ? Palette.network : Palette.cpu)
                        }.padding(9).background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.04)))
                    }.buttonStyle(.plain)
                }
            }
            SectionRule()
            HStack {
                DetailLabel(text: "占用较高的进程")
                Button("管理进程 →") { store.showProcesses() }.buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(Palette.cpu)
            }
            ForEach(store.topCPUProcesses.indices, id: \.self) { index in
                if let process = store.topCPUProcesses[index] {
                    Button {
                        store.selectProcess(process)
                        store.cpuTab = .processes
                    } label: {
                        HStack {
                            ProcessGlyph(process: process).frame(width: 18)
                            Text(process.name).lineLimit(1)
                            Spacer()
                            Text(process.hasResourceAccess ? Format.percent(process.cpuPercent, decimals: 1) : "—").monospacedDigit().frame(width: 53, alignment: .trailing)
                            Text(process.hasResourceAccess ? Format.bytes(process.residentBytes) : "—").monospacedDigit().foregroundStyle(.secondary).frame(width: 65, alignment: .trailing)
                        }.font(.system(size: 11)).padding(.vertical, 2).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .lineLimit(1).frame(height: 20)
                } else {
                    Color.clear.frame(height: 20).accessibilityHidden(true)
                }
            }
            SectionRule()
            HStack {
                Text("负载 \(cpu.loadAverage.map { String(format: "%.2f", $0) }.joined(separator: " / "))")
                Spacer()
                Text(Format.thermal)
            }.font(.system(size: 10)).foregroundStyle(.secondary)
            KeyValueRow(label: "系统运行时间", value: Format.uptime(cpu.uptime))
            KeyValueRow(label: "可见进程 / 可读线程", value: "\(store.processes.count) / \(store.processes.compactMap(\.threads).map(Int.init).reduce(0, +))")
            KeyValueRow(label: "CPU 估算功率", value: store.snapshot?.chip.watts["CPU"].map { String(format: "%.2f W", $0) } ?? "—")
            Text("CPU 与进程按整机总算力归一化；每个核心按自身 100% 计。")
                .font(.system(size: 9)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct CoreDetailView: View {
    @ObservedObject var store: MonitorStore
    var cpu: CPUReading
    private var selected: CoreReading? { cpu.cores.first { $0.id == store.selectedCore } }
    private var history: [Double] { store.coreHistories[store.selectedCore ?? 0] ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                StatPair(label: "总使用率", value: Format.percent(cpu.usage, decimals: 1), color: Palette.cpu)
                StatPair(label: "逻辑核心", value: "\(cpu.cores.count) 核")
                StatPair(label: "空闲", value: Format.percent(100 - cpu.usage, decimals: 1))
            }
            DetailLabel(text: "每核使用率", trailing: topology(cpu))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(cpu.cores) { core in
                    Button {
                        store.selectedCore = core.id
                    } label: {
                        VStack(spacing: 8) {
                            HStack {
                                Text(coreLabel(core)).font(.system(size: 9)).foregroundStyle(.secondary)
                                Spacer(minLength: 2)
                                Text(Format.percent(core.usage)).font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                            }
                            Sparkline(values: store.coreHistories[core.id] ?? [], color: core.kind == .efficiency ? Palette.network : Palette.cpu)
                                .frame(height: 20).accessibilityHidden(true)
                        }
                        .padding(7)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(store.selectedCore == core.id ? Palette.cpu.opacity(0.12) : Color.primary.opacity(0.04)))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(store.selectedCore == core.id ? Palette.cpu.opacity(0.6) : .clear, lineWidth: 1))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("\(coreLabel(core))，使用率\(Format.percent(core.usage, decimals: 1))，点击查看趋势")
                }
            }
            if let chip = store.snapshot?.chip {
                CoreFrequencyView(metrics: chip)
            }
            if let selected {
                SectionRule()
                DetailLabel(text: "\(coreLabel(selected)) · 详细趋势", trailing: "最近 \(history.count) 次采样")
                HStack {
                    StatPair(label: "当前", value: Format.percent(selected.usage, decimals: 1), color: Palette.cpu)
                    StatPair(label: "平均", value: Format.percent(history.isEmpty ? 0 : history.reduce(0, +) / Double(history.count), decimals: 1))
                    StatPair(label: "峰值", value: Format.percent(history.max() ?? 0, decimals: 1))
                }
                HistoryChart(store: store, choices: [.init("core.\(selected.id)", coreLabel(selected))])
            }
            Text(cpu.cores.contains { $0.kind == .unknown }
                 ? "按系统逻辑核编号展示。性能核与能效核总数来自系统；无法可靠映射的单核不标注类型。"
                 : "每个核心按自身 100% 计；整机使用率为各逻辑核心的平均值。")
                .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("查看并管理进程 →") { store.showProcesses() }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Palette.cpu)
        }
    }
}
