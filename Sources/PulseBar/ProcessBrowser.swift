import SwiftUI
import MonitorCore

struct ApplicationSummary: Identifiable {
    let id: ProcessApplication
    let members: [ProcessReading]
    let cpu: Double?
    let rss: UInt64?

    static func summarize(_ processes: [ProcessReading], byMemory: Bool) -> [Self] {
        var groups: [ProcessApplication: [ProcessReading]] = [:]
        for process in processes {
            if let app = ProcessApplication(process) { groups[app, default: []].append(process) }
        }
        return groups.map { app, members in
            let readable = members.filter(\.hasResourceAccess)
            return Self(id: app, members: members,
                        cpu: readable.isEmpty ? nil : readable.reduce(0) { $0 + $1.cpuPercent },
                        rss: readable.isEmpty ? nil : readable.reduce(0) { $0 + $1.residentBytes })
        }.sorted {
            if byMemory && ($0.rss ?? 0) != ($1.rss ?? 0) { return ($0.rss ?? 0) > ($1.rss ?? 0) }
            if $0.cpu != $1.cpu { return ($0.cpu ?? -1) > ($1.cpu ?? -1) }
            if $0.id.path != $1.id.path { return $0.id.path < $1.id.path }
            return $0.id.uid < $1.id.uid
        }
    }
}

struct ProcessBrowser<Row: View>: View {
    @ObservedObject var store: MonitorStore
    let row: (ProcessReading) -> Row
    @State private var heldOrder: [ProcessIdentity]?
    @State private var heldApps: [ProcessApplication]?
    @State private var hovering = false
    @State private var lastRank: TimeInterval = -.infinity
    @State private var grouped = false
    private var options: SamplingOptions { store.display.options.sampling }
    private var frozen: Bool {
        (hovering && options.freezeOnHover) || (options.freezeSelection && store.selectedProcess != nil && !grouped)
    }
    @State private var visible = false
    @State private var hits: Set<ProcessIdentity> = []
    @State private var scanned: UInt16?
    @State private var scope: ProcessApplication?
    private var query: ProcessSearch { ProcessSearch(store.search) }
    private var port: UInt16? {
        guard visible, case .port(let value) = query else { return nil }
        return value
    }

    private var matches: [ProcessReading] {
        let rows = options.readableOnly ? results.filter(\.hasResourceAccess) : results
        guard let scope else { return rows }
        return rows.filter { ProcessApplication($0) == scope }
    }

    private var results: [ProcessReading] {
        switch query {
        case .text: return store.filteredProcesses
        case .invalidPort: return []
        case .port(let number):
            guard scanned == number else { return [] }
            return sorted(store.processes.filter { hits.contains($0.identity) })
        case .application(let text):
            let uid = getuid()
            return sorted(store.processes.filter {
                guard (!store.onlyMyProcesses || $0.identity.uid == uid), let app = ProcessApplication($0) else { return false }
                return text.isEmpty || app.name.localizedCaseInsensitiveContains(text)
            })
        }
    }

    private func sorted(_ items: [ProcessReading]) -> [ProcessReading] {
        store.sortByMemory ? items.sorted { $0.residentBytes > $1.residentBytes } : items
    }

    private var emptyMessage: String {
        switch query {
        case .invalidPort: return "请输入 1–65535 的本地端口号"
        case .port(let number): return scanned == number ? "未找到占用此端口的当前用户进程" : "正在查询本地端口…"
        default: return grouped ? "没有匹配的应用" : "没有匹配的进程"
        }
    }

    private func stable<Item: Identifiable>(_ latest: [Item], order: [Item.ID]?) -> [Item] {
        guard let order else { return latest }
        var byID = Dictionary(latest.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        let retained = order.compactMap { byID.removeValue(forKey: $0) }
        return retained + latest.filter { byID[$0.id] != nil }
    }

    var body: some View {
        let processes = matches
        let apps = grouped ? ApplicationSummary.summarize(processes, byMemory: store.sortByMemory) : []
        let hold = frozen || options.rankMode != .live
        let now = ProcessInfo.processInfo.systemUptime
        func reorder() {
            heldOrder = processes.map(\.id)
            heldApps = apps.map(\.id)
            lastRank = now
        }
        return VStack(spacing: 7) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("名称、PID、app:Chrome、port:8080", text: $store.search)
                        .textFieldStyle(.plain).font(.system(size: 11))
                        .accessibilityIdentifier("process-search")
                    if !store.search.isEmpty {
                        Button { store.search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain)
                    }
                }.padding(6).background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.05)))
                Toggle("仅我的", isOn: $store.onlyMyProcesses).toggleStyle(.checkbox).font(.system(size: 10))
                Toggle("按应用", isOn: $grouped).toggleStyle(.button).controlSize(.small)
                    .help("按外层 .app 和用户分组，仅汇总筛选结果中的可读进程。常驻内存相加可能重复计算共享页。")
            }
            HStack {
                if let scope {
                    Button("‹ 应用 · " + scope.name) { self.scope = nil; grouped = true }.foregroundStyle(Palette.cpu)
                } else {
                    Text(grouped ? "应用 · 匹配成员合计" : "进程 · \(processes.count)")
                }
                Button(action: reorder) { Image(systemName: "arrow.clockwise") }.help("立即按当前数值重新排序")
                if frozen { Image(systemName: "pause.fill").help("已固定排名，数值继续刷新") }
                Spacer()
                if grouped || options.showPID {
                    Text(grouped ? "成员" : "PID").frame(width: 45, alignment: .trailing)
                }
                Button { store.sortByMemory = false } label: { Text("CPU" + (store.sortByMemory ? "" : " ↓")) }.frame(width: 59, alignment: .trailing)
                Button { store.sortByMemory = true } label: { Text("内存" + (store.sortByMemory ? " ↓" : "")) }.frame(width: 64, alignment: .trailing)
            }.buttonStyle(.plain).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).padding(.horizontal, 8).lineLimit(1)
            ScrollView {
                LazyVStack(spacing: 1) {
                    if grouped {
                        ForEach(stable(apps, order: hold ? heldApps : nil)) { app in appRow(app) }
                    } else {
                        ForEach(stable(processes, order: hold ? heldOrder : nil)) { process in row(process) }
                    }
                }
            }
            .onHover { inside in
                if inside && !hold { reorder() }
                hovering = inside
            }
            .frame(height: store.search.isEmpty ? 204 : CGFloat(min(204, max(36, 29 * (grouped ? apps.count : processes.count)))))
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.02)))
            .overlay {
                if grouped ? apps.isEmpty : processes.isEmpty {
                    Text(emptyMessage).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
        }
        .onAppear {
            if options.grouped, scope == nil, store.selectedProcess == nil, case .text = query { grouped = true }
            reorder()
        }
        .onChange(of: store.snapshot?.timestamp) { _, _ in
            guard visible else { return }
            if options.shouldRank(last: lastRank, now: now, frozen: frozen) { reorder() }
        }
        .onChange(of: store.sortByMemory) { _, _ in reorder() }
        .onChange(of: store.onlyMyProcesses) { _, _ in reorder() }
        .onChange(of: options.rankMode) { _, _ in reorder() }
        .onChange(of: hits) { _, _ in if heldOrder?.isEmpty != false { reorder() } }
        .onChange(of: scope) { _, _ in reorder() }
        .onChange(of: grouped) { _, new in
            reorder()
            if new { scope = nil; store.selectedProcessID = nil; store.actionMessage = nil }
        }
        .onChange(of: store.search) { _, _ in
            scope = nil
            reorder()
            if case .port = query { grouped = false }
            store.selectedProcessID = nil
            store.actionMessage = nil
        }
        .onChange(of: visible) { _, new in
            if new { reorder() } else { heldOrder = nil; heldApps = nil; hovering = false }
        }
        .background(TrafficWindow(visible: $visible))
        .task(id: port) {
            scanned = nil
            hits = []
            guard let port else { return }
            do {
                try await Task.sleep(for: .milliseconds(250))
                while !Task.isCancelled {
                    let found = try await ProcessSearch.owners(of: port, among: store.processes)
                    try Task.checkCancellation()
                    hits = found
                    scanned = port
                    try await Task.sleep(for: .seconds(3))
                }
            } catch { /* Query or panel changed. */ }
        }
    }

    private func appRow(_ app: ApplicationSummary) -> some View {
        Button {
            grouped = false
            scope = app.id
        } label: {
            HStack(spacing: 7) {
                if let first = app.members.first { ProcessGlyph(process: first).frame(width: 17) }
                Text(app.id.name).truncationMode(.middle)
                Image(systemName: "chevron.right").font(.system(size: 8)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(String(app.members.count)).foregroundStyle(.secondary).frame(width: 45, alignment: .trailing)
                Text(app.cpu.map { Format.percent($0, decimals: 1) } ?? "—").frame(width: 59, alignment: .trailing)
                Text(app.rss.map(Format.bytes) ?? "—").frame(width: 64, alignment: .trailing)
            }.font(.system(size: 10)).monospacedDigit().lineLimit(1).padding(.horizontal, 6).padding(.vertical, 5)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help("\(app.id.path) · UID \(app.id.uid) · 点击查看成员")
    }
}
