import SwiftUI
import MonitorCore

enum DeveloperTab: String, CaseIterable, Identifiable {
    case ports, services, docker, jvm, history, alerts, dashboard, pods
    var id: Self { self }
    var title: String {
        switch self {
        case .ports: return "端口"
        case .services: return "服务"
        case .docker: return "Docker"
        case .jvm: return "JVM"
        case .history: return "回溯"
        case .alerts: return "异常"
        case .dashboard: return "看板"
        case .pods: return "K8s"
        }
    }
}

struct DeveloperTabsView: View {
    @ObservedObject var store: MonitorStore
    var body: some View {
        HStack(spacing: 1) {
            ForEach(store.developerTabs) { tab in
                Button { store.developerTab = tab } label: {
                    Text(tab.title).font(.system(size: 11, weight: .medium))
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity).frame(height: 24)
                        .foregroundStyle(store.developerTab == tab ? Palette.network : .secondary)
                        .background(RoundedRectangle(cornerRadius: 6).fill(store.developerTab == tab ? Palette.network.opacity(0.15) : .clear))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(store.developerTab == tab ? .isSelected : [])
            }
        }.padding(2).background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
    }
}

struct DeveloperPanel: View {
    @ObservedObject var store: MonitorStore
    let action: (ProcessAction, ProcessReading) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if store.panelState == .detail && store.developerTabs.contains(store.developerTab) {
                switch store.developerTab {
                case .ports, .services:
                    DeveloperServicesView(store: store, portsOnly: store.developerTab == .ports, action: action).id(store.developerTab)
                case .docker: DeveloperDockerView(alertsEnabled: store.developerMode.includes(.alerts))
                case .jvm: DeveloperJVMView(store: store)
                case .history: ReplayPanel(store: store)
                case .alerts: AlertPanel(store: store)
                case .dashboard: DevDashboard(store: store)
                case .pods: PodPanel()
                }
            }
        }
    }
}

private struct ReplayPanel: View {
    @ObservedObject var store: MonitorStore
    @AppStorage(DevPref.recording) private var recording = false
    @State private var kind = 5
    @State private var rows = [DevPoint]()
    @State private var cursor: Int?
    @State private var clear = false
    @State private var pending = false
    @State private var generation = 0
    @State private var noMatch = false
    private var selected: DevPoint? {
        guard let cursor else { return rows.last }
        return rows.min { abs($0.time - cursor) < abs($1.time - cursor) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Toggle("本机记录", isOn: $recording).toggleStyle(.switch).controlSize(.mini)
                Spacer()
                Button("清除…") { clear = true }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
            Text("仅保存本用户的进程名、身份、CPU、内存及收藏端口。停用后保留已有记录，异常最多保存 7 天。")
                .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if clear {
                HStack {
                    Text("删除进程历史及异常记录？")
                    Spacer()
                    Button("取消") { clear = false }
                    Button("确认删除", role: .destructive) {
                        store.clearDevHistory()
                        rows.removeAll()
                        generation += 1
                        clear = false
                        cursor = nil
                    }
                }.controlSize(.small)
            }
            if let message = store.devFeed.error { Text(message).foregroundStyle(.orange) }
            Picker("范围", selection: $kind) {
                Text("1 小时 · 5 秒").tag(5)
                Text("24 小时 · 1 分").tag(60)
                Text("收藏 · 30 秒").tag(30)
            }.labelsHidden().pickerStyle(.segmented)
            if noMatch { Text("该时段没有进程记录，以下显示可用数据。").foregroundStyle(.orange) }
            if let point = selected {
                HStack {
                    Text(Date(timeIntervalSince1970: Double(point.time)), format: .dateTime.month().day().hour().minute().second())
                        .monospacedDigit()
                    Spacer()
                    Button("最新") { cursor = nil }.buttonStyle(.plain).foregroundStyle(Palette.network)
                }
                ReplayGraph(rows: rows, cursor: $cursor).frame(height: 90)
                HStack {
                    Text("CPU " + Format.percent(point.cpu, decimals: 1)).foregroundStyle(Palette.cpu)
                    Spacer()
                    Text("内存 " + Format.percent(point.memory)).foregroundStyle(Palette.memory)
                    Spacer()
                    Text("磁盘 " + (point.io.map(Format.rate) ?? "—")).foregroundStyle(Palette.network)
                }.monospacedDigit()
                SectionRule()
                DetailLabel(text: kind == 30 ? "收藏端口 · 24 小时" : "当时 CPU 前十", trailing: "整机占比 · RSS")
                if kind == 30 {
                    if point.favorite.isEmpty { Text("该时刻未找到收藏端口的进程").foregroundStyle(.secondary) }
                    ForEach(point.favorite.keys.sorted(), id: \.self) { key in
                        if let p = point.favorite[key] { row(p, label: key) }
                    }
                } else {
                    ForEach(point.leaders) { p in row(p, label: String(p.id.pid)) }
                }
            } else {
                Text(pending ? "正在读取…" : !recording ? "开启本机记录后，可在图表上拖动查看当时的进程。" :
                        kind == 30 ? "在端口页点星标，等待下一次采样。" : "等待下一次进程采样…")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 100)
            }
        }.font(.system(size: 11))
        .task(id: "\(kind)-\(generation)-\(recording)") {
            let target = store.replayTarget
            if let target {
                let desired = Int(Date().timeIntervalSince1970) - target > 3600 ? 60 : 5
                if kind != desired { kind = desired; return }
                store.replayTarget = nil
            }
            noMatch = false
            pending = true
            rows = []
            cursor = nil
            while !Task.isCancelled {
                let result = await store.loadDevPoints(kind: kind)
                guard !Task.isCancelled else { return }
                if pending, let target {
                    if let nearest = result.min(by: { abs($0.time-target) < abs($1.time-target) }), abs(nearest.time-target) <= kind {
                        cursor = nearest.time
                    } else { noMatch = true }
                }
                rows = result
                pending = false
                if !recording { break }
                do { try await Task.sleep(for: .seconds(rows.isEmpty ? 3 : kind)) } catch { break }
            }
        }
    }
    private func row(_ p: RecordedProcess, label: String) -> some View {
        HStack(spacing: 5) {
            Text(p.name).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(label).foregroundStyle(.secondary)
            Text(Format.percent(p.cpu, decimals: 1)).foregroundStyle(Palette.cpu).frame(width: 52, alignment: .trailing)
            Text(Format.bytes(p.bytes)).frame(width: 74, alignment: .trailing)
        }.monospacedDigit()
    }
}

private struct ReplayGraph: View {
    let rows: [DevPoint]
    @Binding var cursor: Int?
    var body: some View {
        GeometryReader { geo in
            let first = rows.first?.time ?? 0
            let last = rows.last?.time ?? 0
            let span = Double(max(1, last - first))
            Canvas { context, size in
                let maxIO = max(1, rows.compactMap(\.io).max() ?? 1)
                func line(_ y: (DevPoint) -> Double?, _ color: Color) {
                    var path = Path()
                    var previous: Int?
                    for row in rows {
                        guard let v = y(row) else { previous = nil; continue }
                        let pt = CGPoint(x: size.width * Double(row.time-first)/span, y: 3 + (size.height-6)*(1-min(max(v,0),1)))
                        if let previous, row.time - previous < 90 { path.addLine(to: pt) }
                        else { path.move(to: pt); context.fill(Path(ellipseIn: CGRect(x: pt.x-1,y: pt.y-1,width: 2,height: 2)), with: .color(color)) }
                        previous = row.time
                    }
                    context.stroke(path, with: .color(color), lineWidth: 1.4)
                }
                line({ $0.cpu / 100 }, Palette.cpu)
                line({ $0.memory / 100 }, Palette.memory)
                line({ $0.io.map { $0 / maxIO } }, Palette.network)
                let x = Double(max(first,min(last,cursor ?? last))-first)/span * size.width
                context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(.secondary))
            }.background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                cursor = first + Int(span * min(1,max(0,value.location.x / max(1,geo.size.width))))
            })
        }.help("拖动查看时间点 · 磁盘曲线按区间峰值缩放")
    }
}

private struct AlertPanel: View {
    @ObservedObject var store: MonitorStore
    @AppStorage(DevPref.cpu) var cpu = 80
    @AppStorage(DevPref.memory) var memory = 500
    @AppStorage(DevPref.threads) var threads = 100
    @AppStorage(DevPref.disk) var disk = 10
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DisclosureGroup("异常阈值") {
                Stepper("CPU 持续 1 分钟 · 单核 \(cpu)%", value: $cpu, in: 10...500, step: 10)
                Stepper("内存持续增长 · 10 分钟 \(memory) MiB", value: $memory, in: 50...10000, step: 50)
                Stepper("线程增长 · 10 分钟 \(threads) 个", value: $threads, in: 10...1000, step: 10)
                Stepper("磁盘剩余低于 \(disk)%", value: $disk, in: 1...50)
            }.controlSize(.small)
            DetailLabel(text: "近期异常", trailing: "同一项 10 分钟内合并")
            if store.devFeed.alerts.isEmpty {
                Label("尚未记录到异常", systemImage: "checkmark.circle").foregroundStyle(Palette.network)
            }
            ForEach(store.devFeed.alerts.prefix(50)) { item in
                Button {
                    store.replayTarget = item.time
                    store.developerTab = .history
                } label: {
                    HStack {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    Text(item.message).lineLimit(2)
                    Spacer()
                    Text(Date(timeIntervalSince1970: Double(item.time)), format: .dateTime.month().day().hour().minute()).foregroundStyle(.secondary)
                    if store.developerMode.includes(.history) { Image(systemName: "chevron.right").foregroundStyle(.tertiary) }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .disabled(!store.developerMode.includes(.history))
                    .help(store.developerMode.includes(.history) ? "查看当时的进程记录" : "进程回溯模块已关闭")
            }
            Text("仅提示，不自动结束进程。JVM 需选中后监测，Docker 可在对应页面启用后台检查。").foregroundStyle(.secondary)
        }.font(.system(size: 11))
    }
}

private struct DevDashboard: View {
    @ObservedObject var store: MonitorStore
    @AppStorage("PulseBar.dev.widgets") var widgets = 31
    let labels = ["CPU","内存","下载","上传","GPU","温度"]
    var body: some View {
        VStack(spacing: 9) {
            HStack {
                Text("最近一分钟").foregroundStyle(.secondary)
                Spacer()
                Menu("自定义") {
                    ForEach(labels.indices, id: \.self) { i in
                        Toggle(labels[i], isOn: Binding(get: { widgets & (1 << i) != 0 }, set: { _ in widgets ^= 1 << i }))
                    }
                }.fixedSize()
            }
            ForEach(labels.indices, id: \.self) { i in
                if widgets & (1 << i) != 0 {
                    let values = [store.cpuHistory, store.memoryHistory, store.downloadHistory, store.uploadHistory, store.gpuHistory, store.temperatureHistory][i]
                    VStack(spacing: 4) {
                        DetailLabel(text: labels[i], trailing: formatted(i, values.last))
                        Sparkline(values: values, color: [Palette.cpu,Palette.memory,Palette.network][i % 3], maximum: i == 0 || i == 4 ? 100 : nil)
                            .frame(height: 34)
                    }
                }
            }
        }.font(.system(size: 11))
    }
    private func formatted(_ i: Int, _ v: Double?) -> String {
        guard let v else { return "—" }
        switch i {
        case 1: return Format.bytes(UInt64(v))
        case 2,3: return Format.rate(v)
        case 5: return String(format: "%.1f°C", v)
        default: return Format.percent(v, decimals: 1)
        }
    }
}
