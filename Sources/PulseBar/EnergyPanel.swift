import SwiftUI
import MonitorCore

struct TierBars: View {
    let chip: ChipMetrics
    var body: some View {
        if let reading = chip.macmon {
            VStack(spacing: 7) {
                ForEach(reading.tiers, id: \.label) { tier in
                    let label = ["E":"能效核", "P":"性能核", "S":"超级核"][tier.label] ?? tier.label
                    bar(label + " ×\(tier.cores.count)", tier.freq_mhz, tier.active_ratio, tier.scaled_ratio,
                        tier.label == "E" ? Palette.network : Palette.cpu)
                }
                bar("GPU", reading.gpuMHz, reading.gpuActive, reading.gpuScaled, Palette.memory)
            }.help("浅色表示活跃时间占比，实色表示按运行频率加权后的负载。右侧显示活跃占比与活跃均频。")
        } else {
            Text("暂无核心组与 GPU 活跃数据").font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 56)
        }
    }

    private func bar(_ label: String, _ mhz: Int, _ active: Double, _ scaled: Double, _ color: Color) -> some View {
        HStack(spacing: 7) {
            Text(label).frame(width: 63, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule().fill(color.opacity(0.4)).frame(width: geo.size.width * min(1, max(0, active)))
                    Capsule().fill(color).frame(width: geo.size.width * min(1, max(0, scaled)))
                }
            }.frame(height: 7)
            Text(Format.percent(active * 100)).foregroundStyle(color).frame(width: 37, alignment: .trailing)
            Text(active > 0 && mhz > 0 ? String(format: "%.2f GHz", Double(mhz) / 1000) : "—")
                .foregroundStyle(.secondary).frame(width: 62, alignment: .trailing)
        }.font(.system(size: 11, weight: .medium)).monospacedDigit().lineLimit(1)
    }
}

struct EnergyPart: Identifiable {
    let id: String
    let title: String
    let tint: Color
    let value: Double?
    static func parts(_ watts: [String: Double]) -> [EnergyPart] {
        let keys: [(String, String, Color)] = [
            ("CPU", "CPU", Palette.cpu), ("GPU", "GPU", Palette.memory),
            ("DRAM", "内存", Palette.network), ("DCS", "内存控制器", .orange),
            ("ANE", "神经引擎", .pink)
        ]
        var result = keys.map { EnergyPart(id: $0.0, title: $0.1, tint: $0.2, value: watts[$0.0]) }
        let other = watts["Chip"].map { max(0, $0 - result.compactMap(\.value).reduce(0,+)) }
        result.append(EnergyPart(id: "other", title: "其他", tint: .secondary, value: other))
        return result
    }
}

struct EnergyPanel: View {
    @ObservedObject var store: MonitorStore
    private var chip: ChipMetrics { store.snapshot?.chip ?? .empty }
    private var parts: [EnergyPart] { EnergyPart.parts(chip.watts) }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            DetailLabel(text: "芯片功率分布", trailing: chip.macmon == nil ? "macmon 暂无读数" :
                "整机 " + (chip.watts["System"].map { String(format: "%.1f W", $0) } ?? "—") + "  ·  macmon")
            HStack(spacing: 18) {
                PowerRing(parts: parts, total: chip.watts["Chip"])
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 9) {
                    ForEach(parts) { part in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Circle().fill(part.tint).frame(width: 6, height: 6)
                                Text(part.title).foregroundStyle(.secondary)
                            }.font(.system(size: 10))
                            Text(part.value.map { String(format: "%.2f W", $0) } ?? "—")
                                .font(.system(size: 13, weight: .medium, design: .rounded)).monospacedDigit()
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }.padding(.horizontal, 6)
            SectionRule()
            TierBars(chip: chip)
            HStack(spacing: 5) {
                Capsule().fill(Palette.cpu.opacity(0.4)).frame(width: 12, height: 5)
                Text("活跃时间")
                Capsule().fill(Palette.cpu).frame(width: 12, height: 5)
                Text("频率加权负载")
                Spacer()
                Text("活跃占比 / 均频")
            }.font(.system(size: 9)).foregroundStyle(.secondary)
            HistoryChart(store: store, choices: [
                .init("watts.Chip", "芯片", unit: " W", secondary: "watts.System", other: "整机"),
                .init("watts.CPU", "CPU", unit: " W", secondary: "watts.GPU", other: "GPU"),
                .init("watts.DRAM", "内存", unit: " W", secondary: "watts.DCS", other: "控制器"),
                .init("watts.ANE", "神经引擎", unit: " W")
            ])
            EnergyLeaders(store: store, gpu: false)
        }
    }
}

private struct PowerRing: View {
    let parts: [EnergyPart]
    let total: Double?
    var body: some View {
        ZStack {
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = size.width / 2 - 6
                let ring = Path(ellipseIn: CGRect(x: 6, y: 6, width: radius*2, height: radius*2))
                context.stroke(ring, with: .color(.primary.opacity(0.06)), lineWidth: 10)
                guard let total, total > 0 else { return }
                var angle = -90.0
                for item in parts {
                    let sweep = 360 * (item.value ?? 0) / total
                    guard sweep > 0 else { continue }
                    let gap = min(1.2, sweep * 0.1)
                    var arc = Path()
                    arc.addArc(center: center, radius: radius, startAngle: .degrees(angle + gap),
                               endAngle: .degrees(angle + sweep - gap), clockwise: false)
                    context.stroke(arc, with: .color(item.tint), lineWidth: 10)
                    angle += sweep
                }
            }
            VStack(spacing: 1) {
                Text(total.map { String(format: "%.1f", $0) } ?? "—")
                    .font(.system(size: 23, weight: .semibold, design: .rounded)).monospacedDigit()
                Text("芯片 · W").font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }.frame(width: 110, height: 110)
    }
}

struct EnergyLeaders: View {
    @ObservedObject var store: MonitorStore
    let gpu: Bool
    var body: some View {
        let rows = gpu ? store.gpuLeaders : store.powerLeaders
        VStack(spacing: 6) {
            DetailLabel(text: gpu ? "GPU 活跃进程" : "高耗能进程", trailing: gpu ? "GPU 时间占比" : "CPU + 可归属 GPU · 估算")
            ForEach(rows.indices, id: \.self) { index in
                Group {
                    if let process = rows[index], let power = store.processEnergy[process.id] {
                        Button {
                            store.selectProcess(process)
                            store.showProcesses()
                        } label: {
                            HStack(spacing: 6) {
                                ProcessGlyph(process: process)
                                Text(process.name).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                                Text("PID \(String(process.id.pid))").foregroundStyle(.secondary)
                                Text(gpu ? Format.percent(power.gpuPercent ?? 0, decimals: 1) :
                                        String(format: "%.3f W", power.watts ?? 0))
                                    .foregroundStyle(gpu ? Palette.memory : Palette.cpu).frame(width: 70, alignment: .trailing)
                            }.font(.system(size: 11)).monospacedDigit().contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    } else { Color.clear }
                }.frame(height: 17)
            }
        }.overlay {
            if rows.allSatisfy({ $0 == nil }) { Text("暂无可归属的活跃进程").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct MemoryComposition: View {
    let memory: MemoryReading
    var body: some View {
        let segments: [(String, UInt64, Color)] = [
            ("应用", memory.details?.app ?? 0, Palette.memory),
            ("有线", memory.wired, Palette.cpu),
            ("压缩", memory.compressed, Palette.network)
        ]
        VStack(spacing: 6) {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    ForEach(segments.indices, id: \.self) { index in
                        let item = segments[index]
                        Rectangle().fill(item.2)
                            .frame(width: proxy.size.width * Double(item.1) / Double(max(1, memory.total)))
                    }
                    Spacer(minLength: 0)
                }.background(Color.primary.opacity(0.08)).clipShape(Capsule())
            }.frame(height: 9)
            HStack {
                ForEach(segments.indices, id: \.self) { index in
                    let item = segments[index]
                    HStack(spacing: 4) {
                        Circle().fill(item.2).frame(width: 6, height: 6)
                        Text(item.0)
                        Text(Format.bytes(item.1)).monospacedDigit().foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }.font(.system(size: 10)).lineLimit(1).minimumScaleFactor(0.8)
        }
    }
}
