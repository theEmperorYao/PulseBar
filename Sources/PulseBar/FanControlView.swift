import SwiftUI
import Combine
import AppKit
import FanControlIPC

struct FanControlView: View {
    @ObservedObject var client: FanControlClient
    var visible = true
    private let refreshTimer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("风扇控制").font(.system(size: 12, weight: .semibold))
                Spacer()
                if client.isBusy { ProgressView().controlSize(.mini) }
                Text(client.authorization == .enabled ? "独立辅助服务" : "需系统授权").font(.system(size: 9)).foregroundStyle(.secondary)
            }
            switch client.authorization {
            case .enabled:
                if let status = client.status {
                    ForEach(status.fans) { fan in FanControlRow(fan: fan, client: client) }
                    if status.fans.isEmpty { Text("没有可控制的风扇").font(.system(size: 11)).foregroundStyle(.secondary) }
                    if status.leaseRemainingSeconds != nil {
                        Button("结束接管并恢复系统自动") { client.disconnect(); client.refreshStatus() }.font(.system(size: 10)).controlSize(.small)
                    }
                } else {
                    Button("读取风扇控制状态") { client.refreshStatus() }.controlSize(.small)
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
            if let message = client.message {
                Text(message).font(.system(size: 10)).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: visible) {
            // A quick pass over Sensors should not trigger synchronous signature checks.
            guard visible else { return }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            refreshIfIdle()
        }
        .onReceive(refreshTimer) { _ in
            if visible && client.authorization == .enabled && !client.isBusy { client.refreshStatus() }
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
    @State private var target: Double = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Image(systemName: "fan").foregroundStyle(.secondary)
                Text(fan.name).fontWeight(.medium)
                Text(fan.mode == .automatic ? "系统自动" : fan.mode == .manual ? "手动目标" : "未知模式")
                    .font(.system(size: 9)).foregroundStyle(fan.mode == .automatic ? Color.green : Color.orange)
                Spacer()
                Text(String(format: "%.0f rpm", fan.currentRPM)).monospacedDigit()
            }.font(.system(size: 11))
            if fan.canControl && fan.maximumRPM > fan.minimumRPM {
                HStack(spacing: 9) {
                    Slider(value: Binding(get: { max(fan.minimumRPM, min(fan.maximumRPM, target)) }, set: { target = $0 }), in: fan.minimumRPM...fan.maximumRPM, step: 1)
                        .accessibilityLabel(fan.name + "目标转速")
                    Text(String(format: "%.0f", max(fan.minimumRPM, min(fan.maximumRPM, target))))
                        .font(.system(size: 11, design: .monospaced)).frame(width: 42, alignment: .trailing)
                }
                HStack {
                    Text(String(format: "%.0f–%.0f rpm", fan.minimumRPM, fan.maximumRPM)).font(.system(size: 9)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("系统自动") { client.setAutomatic(fanIndex: fan.id) }
                    Button("应用目标") { client.setTargetRPM(fanIndex: fan.id, rpm: max(fan.minimumRPM, min(fan.maximumRPM, target))) }
                }.controlSize(.mini).font(.system(size: 10)).disabled(client.isBusy)
            } else if let reason = fan.unavailableReason { Text(reason).font(.system(size: 9)).foregroundStyle(.secondary) }
        }
        .padding(9).background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.035)))
        .onAppear { target = fan.targetRPM ?? max(fan.minimumRPM, fan.currentRPM) }
    }
}
