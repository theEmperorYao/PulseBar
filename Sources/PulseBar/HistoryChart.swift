import SwiftUI
import MonitorCore

struct ChartMetric {
    let key, title, unit, other: String
    let secondary: String?
    var identity: String { key + "/" + (secondary ?? "") }
    init(_ key: String, _ title: String, unit: String = "%", secondary: String? = nil, other: String = "") {
        self.key = key
        self.title = title
        self.unit = unit
        self.secondary = secondary
        self.other = other
    }

    func format(_ value: Double?) -> String {
        guard let value else { return "—" }
        if unit == "B/s" { return Format.rate(value) }
        if unit == " rpm" || unit == " 次" { return String(format: "%.0f", value) + unit }
        return String(format: "%.1f", value) + unit
    }
}

struct HistoryChart: View {
    @ObservedObject var store: MonitorStore
    let choices: [ChartMetric]
    var color = Palette.cpu
    @State private var selected = ""
    @State private var hover: CGFloat?

    var body: some View {
        let color = store.display.tint == .blue ? self.color : Color(nsColor: store.display.tint.ink)
        if !store.style.hideCharts.contains(store.activeSection), let metric = choices.first(where: { $0.identity == selected }) ?? choices.first {
            VStack(spacing: 5) {
                HStack(spacing: 2) {
                    ForEach(HistoryRange.allCases, id: \.self) { range in
                        Button { store.historyRange = range } label: {
                            Text(range.title).font(.system(size: 10, weight: .medium))
                                .foregroundStyle(range == store.historyRange ? Color.primary : Color.secondary)
                                .frame(maxWidth: .infinity).frame(height: 19)
                                .background(RoundedRectangle(cornerRadius: 5).fill(range == store.historyRange ? color.opacity(0.21) : Color.clear))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(range == store.historyRange ? .isSelected : [])
                    }
                }.padding(2).background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.045)))
                HistoryPlot(rows: store.history[store.historyRange], range: store.historyRange,
                            metric: metric, color: color, hover: $hover)
                HStack(spacing: 5) {
                    Circle().fill(color).frame(width: 6, height: 6)
                    if choices.count > 1 {
                        Menu {
                            ForEach(choices, id: \.identity) { option in
                                Button(option.title + (option.other.isEmpty ? "" : " / " + option.other)) {
                                    selected = option.identity
                                }
                            }
                        } label: {
                            Text(metric.title)
                        }.menuStyle(.borderlessButton).fixedSize().controlSize(.small)
                    } else { Text(metric.title) }
                    if metric.secondary != nil {
                        Circle().fill(Palette.memory).frame(width: 6, height: 6)
                        Text(metric.other)
                    }
                    Spacer(minLength: 2)
                    if !store.history.saved { Text("历史写入失败").foregroundStyle(.orange) }
                    else { Text(store.historyRange == .live ? "自适应采样" : "每 \(store.historyRange.step) 秒均值").foregroundStyle(.secondary) }
                }.font(.system(size: 10)).lineLimit(1).frame(height: 18)
            }
        }
    }
}

private struct HistoryPlot: View {
    let rows: [HistoryBucket]
    let range: HistoryRange
    let metric: ChartMetric
    let color: Color
    @Binding var hover: CGFloat?

    private var count: Int { range.rawValue / range.step }
    private var end: Int { rows.last?.time ?? 0 }
    private var start: Int { end - (count - 1) * range.step }
    private func x(_ time: Int) -> CGFloat { CGFloat(time - start) / CGFloat(range.rawValue - range.step) }
    private func timestamp(_ time: Int) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(time))
        return date.formatted(date: range.rawValue >= 86400 ? .numeric : .omitted,
                              time: range.rawValue <= 3600 ? .standard : .shortened)
    }

    var body: some View {
        let values = rows.compactMap { $0[metric.key] }
        let second = metric.secondary.map { key in rows.compactMap { $0[key] } } ?? []
        let peak = max(values.max() ?? 0, second.max() ?? 0)
        let ceiling = metric.unit == "%" ? max(100, peak) : max(1, peak * 1.08)
        let time = start + Int(((hover ?? 1) * CGFloat(count - 1)).rounded()) * range.step
        let point = rows.last { $0.time == time }
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                if hover != nil {
                    Text(timestamp(time)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(metric.format(point?[metric.key])).foregroundStyle(color)
                    if let key = metric.secondary { Text(metric.format(point?[key])).foregroundStyle(Palette.memory) }
                } else {
                    Text(range.title + "前").foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if !values.isEmpty {
                        Text("均值 " + metric.format(values.reduce(0,+) / Double(values.count))).foregroundStyle(color)
                        Text("峰值 " + metric.format(values.max())).foregroundStyle(color)
                    }
                    Spacer(minLength: 0)
                    Text("现在").foregroundStyle(.secondary)
                }
            }.font(.system(size: 10)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8).frame(height: 14)
            GeometryReader { proxy in
                Canvas { context, size in
                    let width = size.width - 4
                    for i in 0...2 {
                        let y = CGFloat(i) * (size.height - 2) / 2 + 1
                        context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 0.5)), with: .color(Palette.hairline))
                    }
                    func trace(_ key: String, _ ink: Color) {
                        var path = Path()
                        var area = Path()
                        var previous: CGPoint?
                        var last: Int?
                        for row in rows {
                            guard let v = row[key] else { continue }
                            let p = CGPoint(x: 2 + x(row.time) * width, y: size.height - 2 - (size.height - 4) * CGFloat(max(0, v) / ceiling))
                            if last == row.time - range.step {
                                path.addLine(to: p)
                            } else {
                                if let previous {
                                    area.addLine(to: CGPoint(x: previous.x, y: size.height))
                                    area.closeSubpath()
                                }
                                area.move(to: CGPoint(x: p.x, y: size.height))
                                path.move(to: p)
                                context.fill(Path(ellipseIn: CGRect(x: p.x - 1.5, y: p.y - 1.5, width: 3, height: 3)), with: .color(ink))
                            }
                            area.addLine(to: p)
                            previous = p
                            last = row.time
                        }
                        if let previous {
                            area.addLine(to: CGPoint(x: previous.x, y: size.height))
                            area.closeSubpath()
                        }
                        context.fill(area, with: .linearGradient(Gradient(colors: [ink.opacity(0.28), ink.opacity(0.025)]),
                            startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                        context.stroke(path, with: .color(ink), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                    }
                    trace(metric.key, color)
                    if let key = metric.secondary { trace(key, Palette.memory) }
                    if hover != nil {
                        let cursor = 2 + x(time) * width
                        context.fill(Path(CGRect(x: cursor, y: 0, width: 1, height: size.height)), with: .color(.secondary))
                        for (key, tint) in [(metric.key, color), (metric.secondary ?? "", Palette.memory)] {
                            guard let number = point?[key] else { continue }
                            let y = size.height - 2 - (size.height - 4) * CGFloat(max(0, number) / ceiling)
                            context.fill(Path(ellipseIn: CGRect(x: cursor - 3, y: y - 3, width: 6, height: 6)), with: .color(tint))
                        }
                    }
                }
                .overlay {
                    if values.isEmpty && second.isEmpty {
                        Text("这段时间暂无记录").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location): hover = max(0, min(1, (location.x - 2) / max(1, proxy.size.width - 4)))
                    case .ended: hover = nil
                    }
                }
            }.frame(height: 60)
        }
    }
}
