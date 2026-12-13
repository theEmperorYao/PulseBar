import SwiftUI
import MonitorCore

struct LinkMetricsView: View {
    let metrics: LinkMetrics
    @State private var selected: String?

    private var current: LinkMetrics.Interface? {
        metrics.interfaces.first { $0.id == selected }
            ?? metrics.interfaces.first { $0.id == metrics.wifi?.interface }
            ?? metrics.interfaces.first { $0.counters.received > 0 || $0.counters.sent > 0 }
            ?? metrics.interfaces.first
    }

    var body: some View {
        if let wifi = metrics.wifi {
            SectionRule()
            DetailLabel(text: "Wi-Fi · \(wifi.interface)", trailing: wifi.band ?? "")
            VStack(spacing: 3) {
                WiFiNameView(interface: wifi.interface)
                if let signal = wifi.signal { KeyValueRow(label: "信号 RSSI", value: "\(signal) dBm") }
                if let noise = wifi.noise { KeyValueRow(label: "噪声", value: "\(noise) dBm") }
                if let signal = wifi.signal, let noise = wifi.noise {
                    KeyValueRow(label: "信噪比", value: "\(signal - noise) dB")
                }
                if let channel = wifi.channel {
                    KeyValueRow(label: "信道", value: String(channel) + (wifi.widthMHz.map { " · \($0) MHz" } ?? ""))
                }
                if let tx = wifi.transmitMbps {
                    KeyValueRow(label: "发送链路速率", value: tx.formatted() + " Mbps")
                }
            }
        }
        if let link = current {
            SectionRule()
            HStack {
                DetailLabel(text: "独立接口")
                Picker("接口", selection: Binding(get: { link.id }, set: { selected = $0 })) {
                    ForEach(metrics.interfaces) { item in
                        Text(item.id.hasPrefix("utun") ? "\(item.id) · 隧道" : item.id).tag(item.id)
                    }
                }.labelsHidden().fixedSize().controlSize(.small)
            }
            VStack(spacing: 3) {
                let counts = link.counters
                KeyValueRow(label: "下载 / 上传", value: "\(link.download.map(Format.rate) ?? "—") / \(link.upload.map(Format.rate) ?? "—")")
                KeyValueRow(label: "接收 / 发送", value: "\(Format.bytes(counts.received)) / \(Format.bytes(counts.sent))")
                KeyValueRow(label: "数据包 · 收 / 发", value: "\(counts.packetsIn.formatted()) / \(counts.packetsOut.formatted())")
                KeyValueRow(label: "错误 · 收 / 发", value: "\(counts.errorsIn.formatted()) / \(counts.errorsOut.formatted())")
                KeyValueRow(label: "MTU", value: "\(counts.mtu) B")
            }
            Text("累计值来自系统接口计数器。切换仅影响本段，隧道与物理接口流量不相加。")
                .font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}
