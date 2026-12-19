import SwiftUI
import Combine
import Charts
import AppKit
import FanControlIPC
import MonitorCore

struct FanControlView: View {
    @ObservedObject var client: FanControlClient
    let temperatures: [SensorValue]
    var readings = SensorReading.empty
    var visible = true
    private var monitored: [FanControlCapability] {
        guard let ranges = readings.fanRanges else { return [] }
        return ranges.keys.sorted().compactMap { index in
            guard let range = ranges[index],
                  let sensor = readings.fans.first(where: { $0.id == "F\(index)Ac" }) else { return nil }
            return FanControlCapability(id: index, name: sensor.name, currentRPM: sensor.value,
                minimumRPM: range.lowerBound, maximumRPM: range.upperBound, mode: .unknown,
                targetRPM: nil, canControl: false, unavailableReason: nil)
        }
    }
    @State private var drafts = [Int: String]()
    @State private var confirmRepair = false
    private let refreshTimer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("风扇控制 · 固定 RPM").font(.system(size: 12, weight: .semibold))
                Spacer()
                if client.isBusy { ProgressView().controlSize(.mini) }
                Text(client.status != nil ? "服务已连接" : client.authorization == .enabled ? "服务未连接" : "需系统授权").font(.system(size: 9)).foregroundStyle(.secondary)
            }
            if let message = client.message {
                Text(message).font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            switch client.authorization {
            case .enabled:
                if let status = client.status {
                    if status.fans.isEmpty { Text("没有可控制的风扇").font(.system(size: 11)).foregroundStyle(.secondary) }
                    if status.leaseRemainingSeconds != nil || !client.profiles.isEmpty {
                        Button("结束接管并恢复系统自动") { client.disconnect(); client.refreshStatus() }.font(.system(size: 10)).controlSize(.small)
                    }
                } else {
                    HStack {
                        if client.connectionFailed {
                            Button("更新辅助服务…") { confirmRepair = true }
                                .buttonStyle(.borderedProminent)
                                .alert("更新 PulseBar 风扇辅助服务？", isPresented: $confirmRepair) {
                                    Button("取消", role: .cancel) {}
                                    Button("更新服务") { Task { await client.repairService() } }
                                } message: {
                                    Text("将移除旧服务并注册当前版本，macOS 可能要求重新批准。完成后只读取风扇状态，不会自动接管。")
                                }
                        }
                        Button("重新连接") { client.refreshStatus() }
                    }.controlSize(.small).disabled(client.repairing || client.isBusy)
                }
            case .notRegistered:
                Text("监控无需授权。启用调速时，由你批准 PulseBar 辅助服务。")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                Button("启用风扇控制…") { client.requestRegistration() }.controlSize(.small)
            case .requiresApproval:
                Text("请在系统设置中批准 PulseBar 辅助服务；批准前保持只读监控。")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                HStack {
                    Button("打开系统设置") { client.openApprovalSettings() }
                    Button("重新检查") { client.refreshAuthorization(); client.refreshStatus() }
                }.controlSize(.small)
            case .signatureRequired:
                Label("风扇控制的签名检查未通过", systemImage: "lock.shield").font(.system(size: 10)).foregroundStyle(.secondary)
                Button("重新检查") { client.refreshAuthorization() }.controlSize(.small)
            case .unavailable:
                Text("辅助服务不可用，请检查系统设置中的登录项与扩展。")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                Button("检查服务状态") { client.refreshAuthorization() }.controlSize(.small)
            }
            if client.status == nil && !monitored.isEmpty {
                Text("当前只读，可以预填转速。连接后需手动点击各自的应用按钮。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(client.status?.fans ?? monitored) { fan in
                FanControlRow(fan: fan, client: client, draft: $drafts[fan.id])
            }
            if let status = client.status, status.fans.contains(where: { $0.canControl }) {
                DisclosureGroup("转速方案") {
                    FanSpeedLibrary(client: client, fans: status.fans, drafts: drafts)
                }
                DisclosureGroup("同步调节与温控曲线") {
                    FanEditor(client: client, fans: status.fans, temperatures: temperatures)
                }
            }
        }
        .task(id: visible) {
            // A quick pass over Sensors should not trigger synchronous signature checks.
            guard visible else { return }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            refreshIfIdle()
        }
        .onReceive(refreshTimer) { _ in
            if visible && client.status != nil && client.authorization == .enabled && !client.isBusy { client.refreshStatus() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if visible { refreshIfIdle() }
        }
    }

    private func refreshIfIdle() {
        guard !client.isBusy else { return }
        // refreshStatus validates authorization itself before sending a request.
        if client.authorization != .enabled { client.refreshAuthorization() }
        if client.authorization == .enabled { client.refreshStatus() }
    }
}

private struct FanControlRow: View {
    var fan: FanControlCapability
    @ObservedObject var client: FanControlClient

    private struct Takeover: Identifiable {
        let id = UUID()
        let old: Double
        let rpm: Int
    }
    @State private var takeover: Takeover?
    @Binding var draft: String?
    private var low: Int { max(1, Int(ceil(fan.minimumRPM))) }
    private var high: Int { Int(floor(fan.maximumRPM)) }
    private var rpm: Int? {
        if let draft { return Int(draft) }
        return min(high, max(low, Int((fan.targetRPM ?? fan.currentRPM).rounded())))
    }
    private var valid: Bool {
        guard let rpm else { return false }
        return rpm >= low && rpm <= high
    }
    private func submit() {
        guard valid, let rpm, !client.isBusy else { return }
        if let old = fan.takeoverRPM { takeover = Takeover(old: old, rpm: rpm) }
        else if fan.canControl { client.applyFixedRPM(rpm, fanIndex: fan.id) }
    }
    private var mode: String {
        if client.status == nil { return "只读" }
        if fan.mode == .automatic { return "系统自动" }
        if fan.mode == .manual {
            guard let profile = client.profiles[fan.id] else { return "已有手动目标" }
            return profile.kind == .fixed ? "固定转速" : profile.kind.rawValue
        }
        return "模式不可用"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label(fan.name, systemImage: "fan").fontWeight(.semibold)
                Text(mode).foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "实际 %.0f RPM", fan.currentRPM)).monospacedDigit()
            }
            if low < high {
                HStack {
                    ContinuousFanSlider(name: fan.name, target: Double(min(high, max(low, rpm ?? low))),
                                        range: Double(low)...Double(high)) { value in
                        draft = String(value)
                        if fan.canControl { client.moveSlider(fanIndex: fan.id, rpm: value) }
                    }
                    TextField("RPM", text: Binding(get: { draft ?? String(rpm ?? low) }, set: { draft = $0 }))
                        .accessibilityLabel(fan.name + "固定 RPM")
                        .onSubmit { submit() }
                        .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                        .monospacedDigit().frame(width: 64)
                    Text("RPM")
                }
                HStack {
                    Text("\(low)–\(high) RPM").foregroundStyle(valid ? Color.secondary : Color.orange)
                    Spacer()
                    Button("系统自动") { client.setAutomatic(fanIndex: fan.id); draft = nil }
                        .disabled(client.profiles[fan.id] == nil || client.isBusy)
                    Button((fan.takeoverRPM == nil ? "设置转速" : "接管") + fan.name) {
                        submit()
                    }.buttonStyle(.borderedProminent)
                        .disabled(!valid || (!fan.canControl && fan.takeoverRPM == nil) || client.isBusy)
                        .alert(item: $takeover) { item in
                            Alert(title: Text("接管" + fan.name + "？"),
                                  message: Text("现有目标 \(Int(item.old.rounded())) RPM，即将设为 \(item.rpm) RPM。请确认其他调速工具已停止控制。解除接管时会交还系统自动。"),
                                  primaryButton: .default(Text("接管并应用")) {
                                      client.confirmTakeover(fanIndex: fan.id, observedRPM: item.old, rpm: item.rpm)
                                  }, secondaryButton: .cancel(Text("取消")))
                        }
                }.controlSize(.small)
                if !valid { Text("请输入范围内的整数转速。").foregroundStyle(.orange) }
            }
            if let profile = client.profiles[fan.id], let target = fan.targetRPM, fan.mode == .manual {
                Text(String(format: "当前目标 %.0f RPM", target) +
                    (profile.kind == .fixed ? "" : " · " + (profile.sensor.isEmpty ? "CPU 均温" : profile.sensor)))
                    .foregroundStyle(.secondary)
            }
            if let reason = fan.unavailableReason { Text(reason).foregroundStyle(.secondary) }
        }
        .onChange(of: client.profiles[fan.id]) { old, new in
            if old != nil && new == nil { draft = nil }
            if let fixed = new?.fixedRPM, client.sliderTargets[fan.id] == nil { draft = String(fixed) }
        }
        .font(.system(size: 12))
        .padding(10).background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.045)))
    }
}

private struct FanEditor: View {
    @ObservedObject var client: FanControlClient
    let fans: [FanControlCapability]
    let temperatures: [SensorValue]
    @State private var scope = -1
    @State private var rule = FanProfile()
    private var selected: [FanControlCapability] { fans.filter { scope == -1 || $0.id == scope } }
    private var key: String { "PulseBar.fan.profile." + String(scope) }

    private func load() {
        if scope >= 0, let active = client.profiles[scope], active.fixedRPM == nil { rule = active; return }
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode(FanProfile.self, from: data),
           saved.degrees.count == 3, saved.speeds.count == 3, saved.valid {
            rule = saved
        } else { rule = FanProfile(); rule.kind = .fixed }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if fans.count > 1 {
                Picker("控制对象", selection: $scope) {
                    Text("同步").tag(-1)
                    ForEach(fans) { Text($0.name).tag($0.id) }
                }.pickerStyle(.segmented).labelsHidden()
            }
            Picker("调速方式", selection: $rule.kind) {
                ForEach(FanProfile.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if rule.kind == .fixed {
                HStack {
                    Slider(value: Binding(get: { Double(rule.percent) }, set: { rule.percent = Int($0) }), in: 0...100, step: 1)
                        .accessibilityLabel("风扇转速范围百分比")
                    Text("\(rule.percent)%").monospacedDigit()
                }
                ForEach(selected) { fan in
                    if let rpm = rule.target(fan, temperature: nil) {
                        Text(fan.name + String(format: "目标 %.0f rpm", rpm))
                    }
                }
            } else {
                Picker("温度来源", selection: $rule.sensor) {
                    Text("CPU 均温").tag("")
                    ForEach(temperatures) { Text($0.name + " · " + $0.id).tag($0.id) }
                    if !rule.sensor.isEmpty && !temperatures.contains(where: { $0.id == rule.sensor }) {
                        Text("不可用 · " + rule.sensor).tag(rule.sensor)
                    }
                }
                if rule.valid {
                    Chart {
                        ForEach(rule.points.indices, id: \.self) { index in
                            let point = rule.points[index]
                            LineMark(x: .value("温度 °C", point.0), y: .value("转速 %", point.1))
                                .symbol(.circle)
                        }
                    }
                    .chartYScale(domain: 0...100)
                    .chartXAxis { AxisMarks(values: rule.points.map { $0.0 }) { value in
                        AxisValueLabel { Text("\(value.as(Int.self) ?? 0)°C") }
                    } }
                    .chartYAxis { AxisMarks(values: [0, 50, 100]) { value in
                        AxisGridLine()
                        AxisValueLabel { Text("\(value.as(Int.self) ?? 0)%") }
                    } }
                    .frame(height: 88).padding(.horizontal, 6)
                }
                if rule.kind == .custom {
                    ForEach(0..<3, id: \.self) { i in
                        HStack {
                            Stepper("\(rule.degrees[i]) °C", value: $rule.degrees[i], in: 20...95)
                            Image(systemName: "arrow.right")
                            Stepper("\(rule.speeds[i])%", value: $rule.speeds[i], in: 0...100, step: 5)
                        }
                    }
                    if !rule.valid { Text("温度须递增，转速不能下降。").foregroundStyle(.orange) }
                } else {
                    Text(rule.points.map { "\($0.0)°C → \($0.1)%" }.joined(separator: "   ·   "))
                }
            }
            Text("0% 为最低转速，100% 为最高转速。高温或读数失效时交还系统。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button(rule.kind == .fixed ? "应用目标" : "应用温控曲线") {
                UserDefaults.standard.set(try? JSONEncoder().encode(rule), forKey: key)
                client.apply(rule, to: selected.map(\.id))
            }.buttonStyle(.borderedProminent)
                .disabled(client.isBusy || !rule.valid || selected.isEmpty || selected.contains { !$0.canControl })
        }
        .font(.system(size: 11)).controlSize(.small)
        .onAppear { load() }.onChange(of: scope) { _, _ in load() }
    }
}
