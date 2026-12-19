import AppKit
import SwiftUI
import Combine
import FanControlIPC

struct FanSpeedSet: Identifiable, Codable, Equatable {
    static let storageKey = "PulseBar.fan.speedSets"
    let id: UUID
    var name: String
    let speeds: [Int: Int]

    static func decode(_ data: Data) -> [Self] {
        (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }

    var summary: String {
        speeds.keys.sorted().compactMap { speeds[$0].map(String.init) }.joined(separator: " / ") + " RPM"
    }

    func applies(to fans: [FanControlCapability]) -> Bool {
        !fans.isEmpty && fans.count == speeds.count && fans.allSatisfy {
            guard let speed = speeds[$0.id], speed > 0 else { return false }
            return $0.canControl && Double(speed) >= $0.minimumRPM && Double(speed) <= $0.maximumRPM
        }
    }
}

struct FanSpeedLibrary: View {
    @ObservedObject var client: FanControlClient
    let fans: [FanControlCapability]
    let drafts: [Int: String]
    @AppStorage(FanSpeedSet.storageKey) private var data = Data()
    @State private var name = ""
    private var sets: [FanSpeedSet] { FanSpeedSet.decode(data) }
    private var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var candidate: FanSpeedSet? {
        var values = [Int: Int]()
        for fan in fans {
            if let input = drafts[fan.id], let speed = Int(input) {
                values[fan.id] = speed
            } else if drafts[fan.id] == nil, fan.mode == .manual, let target = fan.targetRPM {
                values[fan.id] = Int(target.rounded())
            } else { return nil }
        }
        let set = FanSpeedSet(id: UUID(), name: title, speeds: values)
        return set.applies(to: fans) ? set : nil
    }

    private func save(_ values: [FanSpeedSet]) {
        if let encoded = try? JSONEncoder().encode(values) { data = encoded }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(sets) { set in
                HStack {
                    Text(set.name).lineLimit(1)
                    Spacer()
                    Text(set.summary).monospacedDigit().foregroundStyle(.secondary)
                    Button("应用") { client.applyFixedSet(set.speeds) }
                        .disabled(client.isBusy || !set.applies(to: fans))
                    Button { save(sets.filter { $0.id != set.id }) } label: {
                        Image(systemName: "trash")
                    }.accessibilityLabel("删除" + set.name)
                }
            }
            Text(candidate.map { "待保存 " + $0.summary } ?? "请在上方为每个风扇输入转速，或使用当前手动目标。")
                .foregroundStyle(.secondary)
            HStack {
                TextField("方案名称", text: $name).textFieldStyle(.roundedBorder)
                Button("保存方案") {
                    if let set = candidate { save(sets + [set]); name = "" }
                }.disabled(title.isEmpty || candidate == nil || sets.contains { $0.name == title })
            }
        }.font(.system(size: 12)).controlSize(.small).padding(.vertical, 4)
    }
}

// Hosted inside the status item's submenu. Opening it only reads the helper.
struct FanSpeedMenu: View {
    @ObservedObject var client: FanControlClient
    let sets: [FanSpeedSet]
    private let refresh = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("风扇转速", systemImage: "fan").fontWeight(.semibold)
                Spacer()
                Button("全部恢复自动") { client.disconnect(); client.refreshStatus() }
                    .disabled(client.profiles.isEmpty || client.isBusy)
            }
            if let status = client.status {
                if status.fans.isEmpty { Text("未检测到风扇") }
                ForEach(status.fans) { fan in
                    Divider()
                    FanSpeedSlider(fan: fan, client: client, actual: fan.currentRPM)
                }
                if !sets.isEmpty {
                    Divider()
                    Text("转速方案").foregroundStyle(.secondary)
                    ForEach(sets) { set in
                        Button {
                            client.applyFixedSet(set.speeds)
                        } label: {
                            HStack {
                                Text(set.name).lineLimit(1)
                                Spacer()
                                Text(set.summary).monospacedDigit()
                            }.frame(maxWidth: .infinity)
                        }.disabled(!set.applies(to: status.fans) || client.isBusy)
                    }
                }
            } else {
                Text(client.isBusy ? "正在读取风扇…" : "未连接，请在风扇设置中检查辅助服务。")
                    .foregroundStyle(.secondary)
            }
            Text(client.message ?? "拖动滑块直接调节转速")
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .font(.system(size: 12)).controlSize(.small)
        .onAppear { if !client.isBusy { client.refreshStatus() } }
        .onReceive(refresh) { _ in
            if client.sliderTargets.isEmpty && !client.isBusy && client.status != nil && client.profiles.isEmpty {
                client.refreshStatus()
            }
        }
    }
}

struct FanSpeedSlider: View {
    let fan: FanControlCapability
    @ObservedObject var client: FanControlClient
    let actual: Double
    private var target: Double {
        let value = client.sliderTargets[fan.id].map(Double.init) ?? fan.targetRPM ?? actual
        return max(max(1, fan.minimumRPM), min(fan.maximumRPM, value))
    }
    static func percent(_ rpm: Double, low: Double, high: Double) -> Int {
        guard high > low else { return 0 }
        return Int((min(1, max(0, (rpm - low) / (high - low))) * 100).rounded())
    }
    var body: some View {
        VStack(spacing: 5) {
            HStack {
                Text(fan.name).fontWeight(.medium)
                Text(String(format: "实际 %.0f RPM", actual)).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                if client.profiles[fan.id] != nil && fan.mode == .manual {
                    Button("恢复自动") { client.setAutomatic(fanIndex: fan.id) }.disabled(client.isBusy)
                } else {
                    Text(fan.mode == .automatic ? "系统控制" : "请在设置中确认接管").foregroundStyle(.secondary)
                }
            }
            if fan.maximumRPM > max(1, fan.minimumRPM), fan.canControl {
                HStack(spacing: 10) {
                    ContinuousFanSlider(name: fan.name, target: target,
                                        range: max(1, fan.minimumRPM)...fan.maximumRPM) {
                        client.moveSlider(fanIndex: fan.id, rpm: $0)
                    }
                    let percent = Self.percent(target, low: fan.minimumRPM, high: fan.maximumRPM)
                    Text("\(Int(target.rounded())) (\(percent)%)")
                        .monospacedDigit().frame(width: 87, alignment: .trailing)
                }
            }
        }
    }
}

/// Keep AppKit's continuous action delivery while the mouse is held down.
/// Programmatic updates from hardware readback must never fire an action.
struct ContinuousFanSlider: NSViewRepresentable {
    let name: String
    let target: Double
    let range: ClosedRange<Double>
    let change: (Int) -> Void

    @MainActor final class Handler: NSObject {
        var change: (Int) -> Void
        init(_ change: @escaping (Int) -> Void) { self.change = change }
        @objc func moved(_ slider: NSSlider) {
            guard slider.isEnabled else { return }
            change(Int(slider.doubleValue.rounded()))
        }
    }

    func makeCoordinator() -> Handler { Handler(change) }

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider(value: target, minValue: range.lowerBound, maxValue: range.upperBound,
                              target: context.coordinator, action: #selector(Handler.moved(_:)))
        slider.isContinuous = true
        slider.controlSize = .small
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.change = change
        slider.setAccessibilityLabel(name + "目标转速")
        slider.isEnabled = context.environment.isEnabled
        if slider.minValue != range.lowerBound { slider.minValue = range.lowerBound }
        if slider.maxValue != range.upperBound { slider.maxValue = range.upperBound }
        if !slider.isHighlighted && abs(slider.doubleValue - target) >= 0.5 { slider.doubleValue = target }
    }
}
