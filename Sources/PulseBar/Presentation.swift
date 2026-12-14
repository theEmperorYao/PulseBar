import AppKit
import SwiftUI
import MonitorCore

enum MonitorSection: String, Codable, CaseIterable, Identifiable {
    case cpu, memory, network, disk, system, battery, developer
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return "内存"
        case .network: return "网络"
        case .disk: return "磁盘"
        case .system: return "传感器"
        case .developer: return "开发者"
        case .battery: return "电池"
        }
    }
    var symbol: String {
        switch self {
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .network: return "network"
        case .disk: return "internaldrive"
        case .system: return "thermometer.medium"
        case .developer: return "chevron.left.forwardslash.chevron.right"
        case .battery: return "battery.75percent"
        }
    }
    var color: Color {
        switch self {
        case .cpu: return Palette.cpu
        case .memory: return Palette.memory
        case .network: return Palette.network
        case .disk: return Color(red: 0.62, green: 0.68, blue: 0.79)
        case .system: return .orange
        case .developer: return Palette.network
        case .battery: return .green
        }
    }
}

enum CPUTab: String, CaseIterable, Identifiable {
    case overview = "概览", cores = "核心", gpu = "GPU", energy = "功耗", processes = "进程"
    var id: String { rawValue }
}

enum Palette {
    static let cpu = Color(red: 0.36, green: 0.66, blue: 0.96)
    static let memory = Color(red: 0.68, green: 0.55, blue: 0.96)
    static let network = Color(red: 0.21, green: 0.79, blue: 0.69)
    static let hairline = Color.primary.opacity(0.07)
}

enum Format {
    static func percent(_ value: Double, decimals: Int = 0) -> String {
        String(format: "%.*f%%", decimals, value.isFinite ? max(0, value) : 0)
    }
    private static let memoryFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        return formatter
    }()
    static func capacity(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .decimal)
    }
    static func bytes(_ value: UInt64) -> String {
        memoryFormatter.string(fromByteCount: Int64(min(value, UInt64(Int64.max))))
    }
    static func rate(_ value: Double) -> String {
        let safe = value.isFinite ? max(0, value) : 0
        if safe >= 1_000_000_000 { return String(format: "%.1f GB/s", safe / 1_000_000_000) }
        if safe >= 1_000_000 { return String(format: "%.1f MB/s", safe / 1_000_000) }
        if safe >= 1_000 { return String(format: "%.0f KB/s", safe / 1_000) }
        return String(format: "%.0f B/s", safe)
    }
    static func uptime(_ value: TimeInterval) -> String {
        let seconds = Int(max(0, value))
        return "\(seconds / 86400)天 \((seconds % 86400) / 3600)小时 \((seconds % 3600) / 60)分钟"
    }
    static var thermal: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "散热正常"
        case .fair: return "温度偏高"
        case .serious: return "热压力较高"
        case .critical: return "热压力严重"
        @unknown default: return "热状态未知"
        }
    }
}

struct Trace: Identifiable {
    let id: Int
    let values: [Double]
    let color: Color
}

/// Lightweight native drawing keeps the ten small per-core charts inexpensive.
struct Sparkline: View {
    var values: [Double]
    var color: Color = Palette.cpu
    var maximum: Double? = 100
    var filled = true
    var lineWidth: CGFloat = 1.5

    var body: some View {
        Canvas { context, size in
            guard values.count > 1, size.width > 0, size.height > 0 else { return }
            let ceiling = max(1, maximum ?? ((values.filter(\.isFinite).max() ?? 1) * 1.12))
            let points = values.enumerated().map { index, value in
                CGPoint(x: CGFloat(index + max(0, 60 - values.count)) / CGFloat(max(59, values.count - 1)) * size.width,
                        y: size.height - CGFloat(min(ceiling, max(0, value.isFinite ? value : 0)) / ceiling) * (size.height - 3) - 1)
            }
            var path = Path()
            path.addLines(points)
            if filled, let first = points.first, let last = points.last {
                var area = path
                area.addLine(to: CGPoint(x: last.x, y: size.height))
                area.addLine(to: CGPoint(x: first.x, y: size.height))
                area.closeSubpath()
                context.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.22), color.opacity(0.015)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            }
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
        }
        .accessibilityLabel("最近一分钟趋势，当前\(Format.percent(values.last ?? 0, decimals: 1))")
    }
}

struct CapacityBar: View {
    var fraction: Double
    var color: Color
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.07))
                Capsule().fill(LinearGradient(colors: [color.opacity(0.68), color.opacity(0.95)], startPoint: .leading, endPoint: .trailing)).frame(width: proxy.size.width * CGFloat(min(1, max(0, fraction.isFinite ? fraction : 0))))
            }
        }.frame(height: 4)
    }
}

struct SectionRule: View {
    var body: some View { Rectangle().fill(Palette.hairline).frame(height: 0.5) }
}

struct StatPair: View {
    var label: String
    var value: String
    var color: Color = .primary
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(value).lineLimit(1).minimumScaleFactor(0.75).font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct DetailLabel: View {
    var text: String
    var trailing: String = ""
    var body: some View {
        HStack {
            Text(text).font(.system(size: 12, weight: .semibold))
            Spacer()
            Text(trailing).font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}

struct KeyValueRow: View {
    var label: String
    var value: String
    var body: some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).lineLimit(1).minimumScaleFactor(0.8).monospacedDigit().textSelection(.enabled)
        }.font(.system(size: 12)).padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}
