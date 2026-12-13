import AppKit
import SwiftUI
import MonitorCore

struct DeveloperServicesView: View {
    @ObservedObject var store: MonitorStore
    let portsOnly: Bool
    let action: (ProcessAction, ProcessReading) -> Void
    @State private var services: [LocalService] = []
    @State private var query = ""
    @State private var loaded = false
    @State private var favoritesOnly = false
    @State private var favorites = Set(UserDefaults.standard.stringArray(forKey: DeveloperServices.favoritesKey) ?? [])
    @State private var selection: String?
    @State private var locked: String?
    @State private var aliases = UserDefaults.standard.dictionary(forKey: "PulseBar.developer.alias") as? [String: String] ?? [:]
    @State private var editing: String?
    @State private var draft = ""
    private func title(_ row: Row) -> String {
        if let key = row.endpoint?.key ?? row.service.bindings.first?.key, let alias = aliases[key] {
            return alias
        }
        return row.service.title
    }

    private struct Row: Identifiable {
        let service: LocalService
        let process: ProcessReading
        let endpoint: LocalBinding?
        var id: String { "\(process.id.pid)/\(process.id.startTime)/\(endpoint?.key ?? "")" }
        var port: UInt16 { endpoint?.port ?? service.bindings.first?.port ?? 0 }
    }

    private func rows() -> [Row] {
        let live = Dictionary(store.processes.map { ($0.id, $0) }, uniquingKeysWith: { _, item in item })
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = [Row]()
        for service in services {
            guard let process = live[service.id] else { continue }
            let endpoints: [LocalBinding?] = portsOnly ? service.bindings.map { $0 } : [nil]
            for endpoint in endpoints {
                let ports = endpoint.map { [$0] } ?? service.bindings
                if favoritesOnly && !ports.contains(where: { favorites.contains($0.key) }) { continue }
                if !filter.isEmpty {
                    let text = [service.title, process.name, String(service.id.pid)] + ports.map(\.key) + ports.compactMap { aliases[$0.key] }
                    if !text.contains(where: { $0.localizedCaseInsensitiveContains(filter) }) { continue }
                }
                result.append(Row(service: service, process: process, endpoint: endpoint))
            }
        }
        if portsOnly { result.sort { ($0.port, $0.id) < ($1.port, $1.id) } }
        return result
    }

    var body: some View {
        let list = rows()
        let selected = list.first { $0.id == locked } ?? list.first { $0.id == selection } ?? list.first
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("搜索服务、端口、PID", text: $query)
                    .textFieldStyle(.roundedBorder)
                Toggle("收藏", isOn: $favoritesOnly).toggleStyle(.button)
                if !favorites.isEmpty {
                    Menu("移除收藏") {
                        ForEach(favorites.sorted(), id: \.self) { key in
                            Button(key) { toggle(key) }
                        }
                    }.fixedSize()
                }
            }.controlSize(.small)
            if let selected { inspector(selected) }
            if let message = store.actionMessage {
                Text(message).foregroundStyle(store.actionFailed ? Color.orange : Palette.network).lineLimit(1)
            }
            HStack {
                Text(portsOnly ? "TCP 监听 / UDP 绑定 · \(list.count)" : "服务与运行时 · \(list.count)")
                Spacer()
                Text("PID").frame(width: 44, alignment: .trailing)
                Text("CPU · 整机").frame(width: 56, alignment: .trailing)
                Text("常驻内存").frame(width: 61, alignment: .trailing)
            }.font(.system(size: 10)).foregroundStyle(.secondary).padding(.horizontal, 5)
            if list.isEmpty {
                Text(!loaded ? "正在读取本地服务…" : favoritesOnly ? "暂无匹配的在线收藏端口" : "当前用户没有匹配项")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 66)
            }
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(list) { row in
                        serviceRow(row, selected: selected?.id == row.id)
                    }
                }
            }.frame(height: 258)
        }
        .font(.system(size: 11))
        .onAppear { store.actionMessage = nil }
        .task(id: portsOnly) {
            services = []
            loaded = false
            do {
                while !Task.isCancelled {
                    let snapshot = store.processes
                    if !snapshot.isEmpty {
                        let result = try await DeveloperServices.scan(snapshot, portsOnly: portsOnly)
                        try Task.checkCancellation()
                        services = result
                        loaded = true
                    }
                    try await Task.sleep(for: .milliseconds(snapshot.isEmpty ? 500 : 3000))
                }
            } catch { return }
        }
    }

    private func serviceRow(_ row: Row, selected: Bool) -> some View {
        let p = row.process
        return HStack {
            if let binding = row.endpoint {
                let favorite = favorites.contains(binding.key)
                Button { toggle(binding.key) } label: {
                    Image(systemName: favorite ? "star.fill" : "star").foregroundStyle(favorite ? Color.orange : .secondary)
                }.help(favorite ? "取消收藏" : "收藏端口")
                Text(binding.key).font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(binding.transport == "TCP" ? Palette.network : Palette.memory)
                    .frame(width: 60, alignment: .leading)
            } else { ProcessGlyph(process: p) }
            Text(title(row)).truncationMode(.middle).help(row.service.title)
            Spacer(minLength: 0)
            Text(String(p.id.pid)).frame(width: 44, alignment: .trailing).foregroundStyle(.secondary)
            Text(p.hasResourceAccess ? Format.percent(p.cpuPercent, decimals: 1) : "—")
                .frame(width: 56, alignment: .trailing).foregroundStyle(Palette.cpu)
            Text(p.hasResourceAccess ? Format.bytes(p.residentBytes) : "—")
                .frame(width: 61, alignment: .trailing)
        }
        .lineLimit(1).monospacedDigit().buttonStyle(.plain)
        .padding(.horizontal, 5).frame(height: 25)
        .background(RoundedRectangle(cornerRadius: 5).fill(selected ? Palette.cpu.opacity(0.13) : .clear))
        .contentShape(Rectangle())
        .onHover { if $0 { selection = row.id } }
        .onTapGesture { store.actionMessage = nil; selection = row.id; locked = locked == row.id ? nil : row.id }
        .help("悬停预览，单击选定，再次单击恢复悬停")
    }

    private func inspector(_ row: Row) -> some View {
        let service = row.service
        let endpoint = row.endpoint ?? service.bindings.first(where: { $0.localURL != nil })
        let duration = Date().timeIntervalSince1970 - Double(service.id.startTime) / 1_000_000
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                ProcessGlyph(process: row.process)
                Text(title(row)).fontWeight(.semibold).help(service.title)
                if let key = row.endpoint?.key ?? service.bindings.first?.key {
                    Button {
                        locked = row.id
                        editing = row.id
                        draft = aliases[key] ?? ""
                    } label: { Image(systemName: "pencil") }.buttonStyle(.plain).help("设置 " + key + " 的本机别名")
                }
                if locked == row.id {
                    Button("取消选定") { locked = nil }.buttonStyle(.plain).foregroundStyle(Palette.cpu)
                    if row.process.canTerminate { InlineProcessActions(process: row.process, action: action) }
                }
                Spacer()
                Text(Format.uptime(duration)).foregroundStyle(.secondary)
            }
            if editing == row.id, let key = row.endpoint?.key ?? service.bindings.first?.key {
                HStack {
                    TextField(key + " 的别名，留空恢复", text: $draft).textFieldStyle(.roundedBorder)
                    Button("取消") { editing = nil }
                    Button("保存") {
                        let name = String(draft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
                        aliases[key] = name.isEmpty ? nil : name
                        UserDefaults.standard.set(aliases, forKey: "PulseBar.developer.alias")
                        editing = nil
                    }
                }.controlSize(.small)
            }
            let ports = service.bindings.map(\.key).joined(separator: "  ")
            HStack {
                Text(ports.isEmpty ? "未发现监听端口" : ports).help(ports).foregroundStyle(Palette.network)
                Spacer(minLength: 5)
                Text("PID " + String(service.id.pid)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
            HStack {
                Button("进程管理") {
                    store.search = String(service.id.pid)
                    store.selectProcess(row.process)
                    store.showProcesses()
                }
                Button("复制 PID") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(String(service.id.pid), forType: .string)
                }
                Button("工作目录") {
                    if let directory = service.directory { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: directory) }
                }.disabled(service.directory == nil).help(service.directory ?? "无法读取目录")
                Button("本地网页") {
                    if let url = endpoint?.localURL { NSWorkspace.shared.open(url) }
                }.disabled(endpoint?.localURL == nil).help(endpoint?.localURL?.absoluteString ?? "仅可打开本机 TCP 监听地址")
            }.controlSize(.small)
        }.lineLimit(1).padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    }

    private func toggle(_ key: String) {
        if !favorites.insert(key).inserted { favorites.remove(key) }
        UserDefaults.standard.set(favorites.sorted(), forKey: DeveloperServices.favoritesKey)
    }
}
