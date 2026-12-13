import AppKit
import MonitorCore
import SwiftUI

enum NetworkTab: String, CaseIterable {
    case overview = "概览", quality = "质量", traffic = "流量", proxy = "代理"
}

@MainActor final class NetworkPanelModel: ObservableObject {
    @Published var settings = NetworkSettings()
    @Published var quality = NetworkQuality()
    @Published var system: PublicIPInfo?
    @Published var direct: PublicIPInfo?
    @Published var checked: Date?
    @Published var message: String?
    @Published var loading = false
    private let resolver: PublicIPResolver
    private var lastFailure: Date?
    var needsRefresh: Bool {
        if let lastFailure { return Date().timeIntervalSince(lastFailure) >= 1800 }
        return Date().timeIntervalSince(checked ?? .distantPast) >= 1800
    }

    init(resolver: PublicIPResolver? = nil) {
        self.resolver = resolver ?? PublicIPResolver()
    }

    func rateNotice(compare: Bool) -> String? {
        let paths = compare ? [false, true] : [false]
        let notes = paths.compactMap { direct -> String? in
            let limits = resolver.limited(direct: direct)
            guard let first = limits.min(by: { $0.1 < $1.1 }) else { return nil }
            let names = limits.map { $0.0.rawValue }.joined(separator: "、")
            let date = first.1.formatted(date: Calendar.current.isDateInToday(first.1) ? .omitted : .numeric, time: .standard)
            let prefix = compare ? (direct ? "无应用代理 · " : "系统 · ") : ""
            return prefix + names + " 限流，最早 " + date + " 可重试"
        }
        return notes.isEmpty ? nil : notes.joined(separator: "\n")
    }

    private var route = ""
    private var generation = 0

    func update(route key: String, settings new: NetworkSettings) {
        guard route != key || settings != new else { return }
        settings = new
        route = key
        clear()
        quality = NetworkQuality()
    }

    func clear() {
        generation += 1
        resolver.invalidate()
        lastFailure = nil
        system = nil
        direct = nil
        checked = nil
        message = nil
        loading = false
    }

    func lookup(compare: Bool, fetch: ((Bool) async throws -> PublicIPInfo)? = nil) async {
        guard !Task.isCancelled else { return }
        generation += 1
        let request = generation
        loading = true
        message = nil
        defer { if generation == request { loading = false } }
        let query = fetch ?? { [resolver] direct in try await resolver.lookup(direct: direct) }
        let result = try? await query(false)
        guard !Task.isCancelled, generation == request else { return }
        let other = compare ? try? await query(true) : nil
        guard !Task.isCancelled, generation == request else { return }
        direct = other
        if let result {
            system = result
            lastFailure = nil
            checked = result.observed
        } else {
            lastFailure = Date()
            message = compare && other == nil ? "两个出口均查询失败" : "系统出口查询失败"
            if system != nil { message = (message ?? "") + "，显示上次成功结果" }
        }
        if result != nil && compare && other == nil { message = "未能取得不使用应用代理的出口" }

    }
}

struct NetworkPanel: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject var model: NetworkPanelModel
    @AppStorage("PulseBar.network.autoIP") private var autoIP = false
    @State private var measuring = false
    @State private var lookupTask: Task<Void, Never>?
    @State private var copied: String?
    private var tab: NetworkTab { store.networkTab }
    private var open: Bool { store.panelState == .detail && store.activeSection == .network }
    private var network: NetworkReading { store.snapshot?.network ?? .empty }
    private var route: String { network.interfaceName + "/" + network.localAddress }
    private var showExit: Bool { open && (tab == .overview || tab == .proxy) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch tab {
            case .overview: overview
            case .quality: quality
            case .traffic: traffic
            case .proxy: proxy
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: open ? route : nil) {
            guard open else { return }
            while !Task.isCancelled {
                let settings = await Task.detached(priority: .utility) { NetworkSettings.read() }.value
                guard !Task.isCancelled else { return }
                model.update(route: route, settings: settings)
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .task(id: showExit && autoIP ? route : nil) {
            guard showExit && autoIP else { return }
            try? await Task.sleep(for: .milliseconds(500))
            while !Task.isCancelled {
                if !model.loading && model.needsRefresh {
                    await model.lookup(compare: false)
                }
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .task(id: measuring && open && tab == .quality ? route : nil) {
            guard measuring && open && tab == .quality else { return }
            while !Task.isCancelled {
                let start = ContinuousClock.now
                let ms = try? await NetworkProbe.latency()
                guard !Task.isCancelled else { return }
                model.quality.append(ms)
                try? await Task.sleep(until: start.advanced(by: .seconds(5)), clock: .continuous)
            }
        }
        .onChange(of: open) { _, visible in if !visible { stop() } }
        .onChange(of: tab) { _, _ in stop() }
        .onChange(of: route) { _, _ in lookupTask?.cancel(); model.clear() }
        .onDisappear { stop() }
    }

    private func stop() {
        measuring = false
        lookupTask?.cancel()
        copied = nil
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func address(_ name: String, _ value: String?) -> some View {
        HStack(spacing: 6) {
            KeyValueRow(label: name, value: value ?? "—")
            if let value, !value.isEmpty && value != "—" {
                Button {
                    let board = NSPasteboard.general
                    board.clearContents()
                    if board.setString(value, forType: .string) { copied = name + value }
                } label: {
                    Image(systemName: copied == name + value ? "checkmark" : "doc.on.doc")
                        .frame(width: 14).foregroundStyle(Palette.network)
                }.buttonStyle(.plain).help("复制" + name).accessibilityLabel("复制" + name)
            }
        }
    }

    private var overview: some View {
        Group {
            HStack {
                StatPair(label: "↓ 下载", value: Format.rate(network.downloadBytesPerSecond), color: Palette.network)
                StatPair(label: "↑ 上传", value: Format.rate(network.uploadBytesPerSecond), color: Palette.cpu)
            }
            HistoryChart(store: store, choices: [.init("down", "下载", unit: "B/s", secondary: "up", other: "上传")], color: Palette.network)
            SectionRule()
            DetailLabel(text: "当前连接", trailing: network.interfaceName)
            VStack(spacing: 3) {
                address("本机地址", network.localAddress)
                address("默认网关", model.settings.gateway)
                address("系统 DNS", model.settings.dns.isEmpty ? nil : model.settings.dns.joined(separator: " · "))
            }
            SectionRule()
            exitInfo
        }
    }

    private var exitInfo: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                DetailLabel(text: "公网出口", trailing: model.checked?.formatted(date: .omitted, time: .standard) ?? "")
                if model.loading { ProgressView().controlSize(.mini) }
                Button(tab == .proxy ? "对比两个出口" : "查询一次") {
                    lookupTask?.cancel()
                    let compare = tab == .proxy
                    lookupTask = Task { await model.lookup(compare: compare) }
                }.controlSize(.small).disabled(model.loading)
            }
            if tab == .overview {
                Toggle("自动查询系统出口", isOn: $autoIP).toggleStyle(.switch).controlSize(.mini)
                    .onChange(of: autoIP) { _, enabled in
                        if !enabled { lookupTask?.cancel(); model.clear() }
                    }
                note("仅在概览或代理页打开时自动查询，每 30 分钟一次，网络变化后重新查询。")
            } else {
                note("点击后分别查询两条路径。第二条不使用应用代理，可能暴露原始 IP。VPN 和透明代理仍可能生效。")
                if autoIP { note("系统出口自动查询已开启 · 每 30 分钟一次，可在概览关闭。") }
            }
            note("按需依次查询 IPinfo → IPWho.is → ipapi.co → ipify。接收请求的服务可见出口 IP，60 秒内复用结果。")
            if let notice = model.rateNotice(compare: tab == .proxy) { note(notice) }
            if let message = model.message { Text(message).font(.caption).foregroundStyle(.orange) }
            if let info = model.system { ipDetails(info, title: "系统出口") }
            if tab == .proxy, let info = model.direct {
                SectionRule()
                ipDetails(info, title: "无应用代理")
                if let system = model.system, model.message == nil {
                    note(system.ip == info.ip ? "两个请求的出口地址相同，不能据此判断代理是否生效。" : "本次两个请求使用了不同的出口地址。")
                }
            }
            if model.system != nil || model.direct != nil { note("地区为 IP 归属地估算，运营商取自自治系统注册信息。") }
        }
    }

    private func ipDetails(_ info: PublicIPInfo, title: String) -> some View {
        VStack(spacing: 2) {
            address(title + (info.ip.contains(":") ? " IPv6" : " IPv4"), info.ip)
            KeyValueRow(label: "来源", value: info.provider.rawValue + (info.provider == .ipify ? " · 仅 IP" : ""))
            KeyValueRow(label: "地区", value: info.region ?? "—")
            KeyValueRow(label: "运营商 / ASN", value: [info.isp, info.asn].compactMap { $0 }.joined(separator: " · ").nonEmptyOrDash)
        }
    }

    private var proxy: some View {
        let config = model.settings
        let tunnels = store.snapshot?.links.interfaces.filter { $0.id.hasPrefix("utun") }.map(\.id) ?? []
        return Group {
            DetailLabel(text: "macOS 代理配置", trailing: "全局设置 · 每 10 秒读取")
            VStack(spacing: 3) {
                address("HTTP", config.http)
                address("HTTPS", config.https)
                address("SOCKS", config.socks)
                KeyValueRow(label: "自动配置 / 自动发现", value: (config.pac ? "开" : "关") + " / " + (config.discovery ? "开" : "关"))
                KeyValueRow(label: "活跃隧道", value: tunnels.joined(separator: " · ").nonEmptyOrDash)
            }
            note("隧道接口可能由系统服务创建。代理配置不代表所有应用都走代理。")
            SectionRule()
            exitInfo
        }
    }

    private var traffic: some View {
        let totals = store.history.traffic
        return Group {
            DetailLabel(text: "累计流量", trailing: "主物理接口 · 监控期间")
            VStack(spacing: 9) {
                trafficRow("今日", totals.today.received, totals.today.sent)
                trafficRow("本周", totals.week.received, totals.week.sent)
                trafficRow("本月", totals.month.received, totals.month.sent)
                SectionRule()
                trafficRow("本次启动", network.receivedBytes, network.sentBytes)
            }
            if !store.history.saved { Text("流量记录写入失败").foregroundStyle(.orange).font(.caption) }
            note("仅累计本版本运行期间的流量，切换接口时重新建立基线。")
            SectionRule()
            ProcessTrafficView(store: store)
            SectionRule()
            DetailLabel(text: "最近一分钟峰值")
            trafficRow("收发速率", Format.rate(store.downloadHistory.max() ?? 0), Format.rate(store.uploadHistory.max() ?? 0))
        }
    }

    private func trafficRow(_ label: String, _ down: UInt64, _ up: UInt64) -> some View {
        trafficRow(label, Format.bytes(down), Format.bytes(up))
    }

    private func trafficRow(_ label: String, _ down: String, _ up: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary).frame(width: 65, alignment: .leading)
            Text("↓ " + down).foregroundStyle(Palette.network).frame(maxWidth: .infinity, alignment: .trailing)
            Text("↑ " + up).foregroundStyle(Palette.cpu).frame(maxWidth: .infinity, alignment: .trailing)
        }.font(.system(size: 12)).monospacedDigit().lineLimit(1)
    }

    private func duration(_ value: Double?) -> String {
        value.map { String(format: "%.0f ms", $0) } ?? "—"
    }

    private var quality: some View {
        let q = model.quality
        return Group {
            HStack {
                DetailLabel(text: "HTTPS 响应时间", trailing: "\(q.samples.count) / 60")
                Button(measuring ? "停止检测" : "开始检测") {
                    if !measuring { model.quality = NetworkQuality() }
                    measuring.toggle()
                }.controlSize(.small)
            }
            note("Apple · www.apple.com · 启动后约每 5 秒请求一次，离开此页即停止。包含连接与响应耗时，失败率按请求统计。")
            HStack {
                StatPair(label: "最近", value: duration(q.latest), color: Palette.network)
                StatPair(label: "平均", value: duration(q.average))
                StatPair(label: "抖动", value: duration(q.jitter))
                StatPair(label: "失败率", value: q.failurePercent.map { Format.percent($0, decimals: 1) } ?? "—", color: Palette.cpu)
            }
            Canvas { context, size in
                let step = size.width / 60
                let peak = max(1, q.samples.compactMap { $0 }.max() ?? 0)
                for (index, value) in q.samples.enumerated() {
                    let height = max(3, (value ?? 0) / peak * size.height)
                    let rect = CGRect(x: CGFloat(index + 60 - q.samples.count) * step, y: size.height - height, width: step * 0.72, height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(value == nil ? .orange : Palette.network))
                }
            }.frame(height: 52).background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6))
                .overlay { if q.samples.isEmpty { note(measuring ? "正在检测…" : "检测尚未开始") } }
            note("最近 60 次请求 · 橙色表示请求失败 · 抖动为相邻成功请求的耗时差均值。")
            if let snapshot = store.snapshot { LinkMetricsView(metrics: snapshot.links) }
        }
    }
}

private extension String {
    var nonEmptyOrDash: String { isEmpty ? "—" : self }
}
