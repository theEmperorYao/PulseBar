import SwiftUI
import Darwin

/// Explicit local sockets only. Never inherit a remote context, host, SSH or TLS options.
enum LocalDocker: String, CaseIterable, Identifiable {
    case system = "本机默认", orb = "OrbStack", desktop = "Docker Desktop", colima = "Colima"
    var id: Self { self }
    var socket: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        switch self {
        case .system: return "/var/run/docker.sock"
        case .orb: return home + "/.orbstack/run/docker.sock"
        case .desktop: return home + "/.docker/run/docker.sock"
        case .colima: return home + "/.colima/default/docker.sock"
        }
    }
    static var preferred: Self {
        allCases.first { FileManager.default.fileExists(atPath: $0.socket) } ?? .system
    }

    struct Container: Identifiable, Decodable, Equatable {
        let ID, Names, Image, Ports, State, Status, Project: String
        var id: String { self.ID }
        var running: Bool { State == "running" }
        var group: String { Project.isEmpty ? "独立容器" : "Compose · " + Project }
        var actions: [Action] {
            switch State {
            case "running": return [.stop, .restart]
            case "exited", "created": return [.start]
            default: return []
            }
        }
    }
    struct Stats: Decodable, Equatable {
        let ID, CPUPerc, MemUsage, MemPerc, NetIO, BlockIO, PIDs: String
        static func percent(_ text: String) -> Double? {
            guard text.last == "%", let number = Double(text.dropLast()), number.isFinite, number >= 0 else { return nil }
            return number
        }
        var cpu: Double? { Self.percent(CPUPerc).map { $0 / Double(max(1, ProcessInfo.processInfo.activeProcessorCount)) } }
        var memory: String { MemUsage.split(separator: " ").first.map(String.init) ?? "—" }
    }
    enum Action: String {
        case start, stop, restart
        var title: String {
            switch self {
            case .start: return "启动"
            case .stop: return "停止"
            case .restart: return "重启"
            }
        }
    }
    enum Failure: String, LocalizedError {
        case missing = "找不到 Docker CLI，请检查本机安装。"
        case offline = "本地 Docker 服务不可用，请检查运行状态或切换引擎。"
        case invalid = "容器信息无效或状态已变化，请刷新后重试。"
        case denied = "Docker 命令失败，请检查容器状态及访问权限。"
        var errorDescription: String? { rawValue }
    }

    static func validID(_ id: String) -> Bool {
        id.utf8.count == 64 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func lines<T: Decodable>(_ type: T.Type, _ output: String) throws -> [T] {
        try output.split(whereSeparator: \.isNewline).map { try JSONDecoder().decode(type, from: Data($0.utf8)) }
    }

    private func run(_ args: [String], logs: Bool = false, timeout: Int = 6) async throws -> String {
        try Task.checkCancellation()
        let paths = ["/usr/local/bin/docker", "/opt/homebrew/bin/docker",
                     "/Applications/OrbStack.app/Contents/MacOS/xbin/docker",
                     "/Applications/Docker.app/Contents/Resources/bin/docker"]
        guard let path = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { throw Failure.missing }
        guard FileManager.default.fileExists(atPath: socket) else { throw Failure.offline }
        do {
            return try await DeveloperCLI.run(path: path, args: ["--host", "unix://" + socket] + args, logs: logs, timeout: timeout)
        } catch DeveloperCLI.Failure.denied {
            throw args.first == "ps" ? Failure.offline : Failure.denied
        }
    }

    func containers() async throws -> [Container] {
        // Only request the Compose project label, never arbitrary labels, command lines or environment variables.
        let format = #"{"ID":{{json .ID}},"Names":{{json .Names}},"Image":{{json .Image}},"Ports":{{json .Ports}},"Status":{{json .Status}},"State":{{json .State}},"Project":{{json (.Label "com.docker.compose.project")}}}"#
        let output = try await run(["ps", "-a", "--no-trunc", "--format", format])
        let rows = try Self.lines(Container.self, output)
        guard rows.allSatisfy({ Self.validID($0.id) }), Set(rows.map(\.id)).count == rows.count else { throw Failure.invalid }
        return rows.sorted { $0.Names < $1.Names }
    }

    func report(_ rows: [Container]) {
        for item in rows where item.State == "restarting" || item.Status.contains("unhealthy") {
            DeveloperSignal.post(key: "docker.\(rawValue).\(item.id)", message: "\(item.Names) · " + (item.State == "restarting" ? "容器正在重启" : "健康检查失败"))
        }
    }

    func statistics() async throws -> [String: Stats] {
        let output = try await run(["stats", "--no-stream", "--no-trunc", "--format", "{{json .}}"])
        let entries = try Self.lines(Stats.self, output)
        return Dictionary(entries.map { ($0.ID, $0) }, uniquingKeysWith: { _, new in new })
    }

    func restarts(_ id: String) async throws -> String {
        guard Self.validID(id) else { throw Failure.invalid }
        return try await run(["container", "inspect", "--format", "{{.RestartCount}}", id])
    }

    func logs(_ id: String) async throws -> String {
        guard Self.validID(id) else { throw Failure.invalid }
        return try await run(["logs", "--tail", "40", id], logs: true)
    }

    func perform(_ action: Action, on item: Container) async throws {
        guard Self.validID(item.id), item.actions.contains(action) else { throw Failure.invalid }
        let state = try await run(["container", "inspect", "--format", "{{.Id}} {{.State.Status}} {{.Name}}", item.id])
        guard state == "\(item.id) \(item.State) /\(item.Names)" else { throw Failure.invalid }
        _ = try await run(["container", action.rawValue, item.id], timeout: 30)
    }
}

struct DeveloperDockerView: View {
    let alertsEnabled: Bool
    @AppStorage("PulseBar.docker.engine") private var engine = LocalDocker.preferred
    @AppStorage("PulseBar.docker.watch") private var watch = false
    @State private var generation = 0
    private struct Frame: Equatable {
        var rows: [LocalDocker.Container] = []
        var stats: [String: LocalDocker.Stats] = [:]
        var message: String? = "正在连接本地 Docker…"
    }
    @State private var frame = Frame()
    @State private var selected: String?
    private var rows: [LocalDocker.Container] { frame.rows }
    private var stats: [String: LocalDocker.Stats] { frame.stats }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("引擎", selection: $engine) {
                    ForEach(LocalDocker.allCases) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(width: 140).help(engine.socket)
                Toggle("后台检查", isOn: Binding(get: { alertsEnabled && watch }, set: { watch = $0 }))
                    .toggleStyle(.checkbox).disabled(!alertsEnabled)
                    .help(alertsEnabled ? "每 15 秒检查本地容器状态，不读取日志" : "请在开发者模块中开启异常检测")
                Spacer()
                Text("\(rows.filter(\.running).count) / \(rows.count) 运行").monospacedDigit()
                Button { generation += 1 } label: { Image(systemName: "arrow.clockwise") }.help("刷新")
            }
            if let message = frame.message { Text(message).foregroundStyle(.secondary) }
            if !rows.isEmpty {
                DetailLabel(text: "容器 · CPU 按主机总核数折算", trailing: "CPU           内存")
            }
            let groups = Dictionary(grouping: rows, by: \.group)
            ForEach(groups.keys.sorted(), id: \.self) { group in
                Text(group).fontWeight(.medium).foregroundStyle(.secondary).lineLimit(1)
                ForEach(groups[group] ?? []) { item in
                    DockerRow(item: item, sample: stats[item.id], expanded: selected == item.id) {
                        selected = selected == item.id ? nil : item.id
                    }.equatable()
                    if selected == item.id {
                        ContainerInspector(engine: engine, item: item, stats: stats[item.id]) { generation += 1 }
                            .id(engine.rawValue + item.id)
                    }
                }
                SectionRule()
            }
        }
        .font(.system(size: 11)).controlSize(.small)
        .onChange(of: engine) { _, _ in
            frame = Frame()
            selected = nil
        }
        .task(id: "\(engine.rawValue)-\(generation)-\(alertsEnabled)") {
            let source = engine
            let session = DockerEngine(source)
            var iteration = 0
            while !Task.isCancelled {
                let start = ContinuousClock.now
                do {
                    var latest = rows
                    if iteration % 3 == 0 || latest.isEmpty {
                        latest = try await session.list()
                        try Task.checkCancellation()
                        if alertsEnabled { source.report(latest) }
                    }
                    let sample = try? await session.samples(latest)
                    try Task.checkCancellation()
                    let incomplete = (sample?.count ?? 0) < latest.filter(\.running).count
                    let next = Frame(rows: latest, stats: sample ?? [:],
                        message: latest.isEmpty ? "暂无本地容器" : incomplete ? "部分容器暂无资源统计" : nil)
                    if frame != next { frame = next }
                    if let id = selected, !latest.contains(where: { $0.id == id }) { selected = nil }
                    iteration += 1
                } catch {
                    guard !Task.isCancelled else { return }
                    frame = Frame(message: error.localizedDescription)
                    selected = nil
                }
                let delay = rows.isEmpty ? 10 : 2
                try? await Task.sleep(until: max(start + .seconds(delay), .now + .milliseconds(200)), clock: .continuous)
            }
        }
    }
}

private struct DockerRow: View, Equatable {
    let item: LocalDocker.Container
    let sample: LocalDocker.Stats?
    let expanded: Bool
    let toggle: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.expanded == rhs.expanded && lhs.sample?.CPUPerc == rhs.sample?.CPUPerc &&
            lhs.sample?.MemUsage == rhs.sample?.MemUsage && lhs.sample?.MemPerc == rhs.sample?.MemPerc
    }

    var body: some View {
        let color: Color = item.Status.contains("unhealthy") || item.State == "restarting" ? .orange : (item.running ? Palette.network : .secondary)
        Button(action: toggle) {
            HStack(spacing: 7) {
                Image(systemName: expanded ? "chevron.down" : "chevron.right").frame(width: 9).foregroundStyle(.secondary)
                Circle().fill(color).frame(width: 6, height: 6)
                Text(item.Names).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                VStack(spacing: 3) {
                    Text(sample?.cpu.map { Format.percent($0, decimals: 1) } ?? "—")
                    CapacityBar(fraction: (sample?.cpu ?? 0) / 100, color: Palette.cpu)
                }.frame(width: 51)
                VStack(spacing: 3) {
                    Text(sample?.memory ?? "—")
                    CapacityBar(fraction: (LocalDocker.Stats.percent(sample?.MemPerc ?? "") ?? 0) / 100, color: Palette.memory)
                }.frame(width: 70).help("占容器内存上限的比例")
            }.monospacedDigit().contentShape(Rectangle())
        }.buttonStyle(.plain).help(item.Status)
    }
}

private struct ContainerInspector: View {
    let engine: LocalDocker
    let item: LocalDocker.Container
    let stats: LocalDocker.Stats?
    var refresh: () -> Void
    @State private var pending: LocalDocker.Action?
    @State private var executing = false
    @State private var logs: String?
    @State private var fetching = false
    @State private var restarts = "—"
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.Image).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            KeyValueRow(label: "状态", value: item.Status)
            KeyValueRow(label: "重启次数", value: restarts)
            if !item.Ports.isEmpty {
                Text(item.Ports).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if item.running {
                KeyValueRow(label: "网络收 / 发", value: stats?.NetIO ?? "—")
                KeyValueRow(label: "磁盘读 / 写", value: stats?.BlockIO ?? "—")
                KeyValueRow(label: "任务数", value: stats?.PIDs ?? "—")
            }
            HStack {
                Button(logs == nil ? "查看日志" : "收起日志") {
                    if logs != nil { logs = nil } else { fetching = true }
                }.disabled(fetching)
                Spacer()
                ForEach(item.actions, id: \.self) { action in
                    Button(action.title) { pending = action }
                }.disabled(executing)
            }.padding(.vertical, 4)
            if let pending {
                Text("确认\(pending.title) \(engine.rawValue) 的 \(item.Names)（\(item.id.prefix(12))）？")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("取消") { self.pending = nil }
                    Button("确认\(pending.title)", role: .destructive) {
                        self.pending = nil
                        executing = true
                        errorText = nil
                        Task { @MainActor in
                            defer { executing = false; refresh() }
                            do { try await engine.perform(pending, on: item) }
                            catch { errorText = error.localizedDescription }
                        }
                    }
                }
            }
            if executing { Text("操作中…").foregroundStyle(.secondary) }
            if let errorText { Text(errorText).foregroundStyle(.orange) }
            if let logs {
                ScrollView([.horizontal, .vertical]) {
                    Text(verbatim: logs).font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                }.frame(height: 140)
            }
        }
        .padding(9).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
        .task(id: item.State) {
            pending = nil
            restarts = (try? await engine.restarts(item.id)) ?? "—"
        }
        .task(id: fetching) {
            guard fetching else { return }
            defer { fetching = false }
            do {
                let text = try await engine.logs(item.id)
                logs = text.isEmpty ? "暂无日志" : text
                errorText = nil
            } catch { errorText = error.localizedDescription }
        }
    }
}

/// Direct arguments only. Output and elapsed time are bounded even on a stalled daemon.
enum DeveloperCLI {
    enum Failure: String, LocalizedError {
        case timeout = "操作超时，请核对当前状态。"
        case large = "返回数据过大，已停止读取。"
        case denied = "命令执行失败，请检查服务状态及本机权限。"
        var errorDescription: String? { rawValue }
    }

    static func run(path: String, args: [String], logs: Bool = false, timeout: Int = 6) async throws -> String {
        try Task.checkCancellation()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.environment = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path, "PATH": "/usr/bin:/bin", "LC_ALL": "C"]
        task.arguments = args
        task.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        task.standardOutput = pipe
        if logs { task.standardError = pipe } else { task.standardError = FileHandle.nullDevice }
        let reader = pipe.fileHandleForReading
        let fd = reader.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw Failure.denied }
        try task.run()
        defer {
            if task.isRunning { task.terminate() }
            try? reader.close()
        }
        let deadline = ContinuousClock.now + .seconds(timeout)
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var result = Data()
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let size = read(fd, &buffer, buffer.count)
            if size > 0 {
                guard result.count + size <= (logs ? 131_072 : 2_097_152) else { throw Failure.large }
                result.append(contentsOf: buffer.prefix(size))
                continue
            }
            if size < 0 && errno != EAGAIN && errno != EINTR { throw Failure.denied }
            if size == 0 && !task.isRunning {
                guard task.terminationStatus == 0 else { throw Failure.denied }
                return String(decoding: result, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Failure.timeout
    }
}
