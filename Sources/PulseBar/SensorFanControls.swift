import SwiftUI
import Combine
import MonitorCore
import FanControlIPC

struct SensorFanControls: View {
    @ObservedObject var client: FanControlClient
    let readings: SensorReading
    let edit: () -> Void
    @AppStorage(FanSpeedSet.storageKey) private var saved = Data()
    private let refresh = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    private var sets: [FanSpeedSet] { FanSpeedSet.decode(saved) }
    private var systemControlled: Bool {
        guard let fans = client.status?.fans, !fans.isEmpty else { return false }
        return fans.allSatisfy { $0.mode == .automatic } && client.profiles.isEmpty
    }
    private var selectedSet: FanSpeedSet? {
        sets.first { set in
            set.speeds.count == client.profiles.count &&
            set.speeds.allSatisfy { client.profiles[$0.key]?.fixedRPM == $0.value }
        }
    }
    private var state: String {
        if client.status == nil { return "只读" }
        if systemControlled { return "系统控制" }
        if let selectedSet { return selectedSet.name }
        if client.profiles.values.contains(where: { $0.kind != .fixed }) { return "自动风扇规则" }
        return "手动"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("风扇", systemImage: "fan").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(state).foregroundStyle(.secondary)
            }
            if let status = client.status, !status.fans.isEmpty {
                HStack {
                    Button { client.disconnect(); client.refreshStatus() } label: {
                        Label("使用系统来控制", systemImage: systemControlled ? "checkmark.circle.fill" : "circle")
                    }.disabled(client.profiles.isEmpty && client.sliderTargets.isEmpty)
                    Spacer()
                    Button("编辑风扇规则…", action: edit).buttonStyle(.link)
                }
                if !sets.isEmpty {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(sets) { set in
                                Button((set.id == selectedSet?.id ? "✓ " : "") + set.name) {
                                    client.applyFixedSet(set.speeds)
                                }.disabled(!set.applies(to: status.fans) || client.isBusy)
                                    .help(set.summary)
                            }
                        }
                    }.scrollIndicators(.never)
                }
                ForEach(status.fans) { fan in
                    Divider()
                    let actual = readings.fans.first { $0.id == "F\(fan.id)Ac" }?.value ?? fan.currentRPM
                    FanSpeedSlider(fan: fan, client: client, actual: actual)
                    if let reason = fan.unavailableReason {
                        Text(reason).foregroundStyle(.secondary)
                    }
                }
                if let error = client.message, !error.hasPrefix("目标已应用") {
                    Text(error).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                ForEach(readings.fans) { fan in
                    HStack {
                        Text(fan.name)
                        Spacer()
                        Text(String(format: "%.0f RPM", fan.value)).monospacedDigit()
                    }
                }
                if readings.fans.isEmpty { Text("未检测到风扇").foregroundStyle(.secondary) }
                else {
                    Button("风扇控制设置…", action: edit)
                    Text(client.message ?? (client.isBusy ? "正在读取…" : "连接风扇服务后可直接拖动调速。"))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.system(size: 12)).controlSize(.small)
        .onAppear { if !client.isBusy { client.refreshStatus() } }
        .onReceive(refresh) { _ in
            if client.status != nil && client.profiles.isEmpty && !client.isBusy && client.sliderTargets.isEmpty {
                client.refreshStatus()
            }
        }
    }
}
