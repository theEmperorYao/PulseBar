import SwiftUI
import ServiceManagement
import MonitorCore
import UniformTypeIdentifiers

extension Notification.Name {
    static let showFanSettings = Notification.Name("PulseBar.showFanSettings")
}

struct PreferencesView: View {
    enum Page: String, CaseIterable, Identifiable {
        case global = "通用与外观", menu = "菜单栏编辑器", modules = "总览布局"
        case cpu = "CPU 与 GPU", memory = "内存", disk = "磁盘", network = "网络", system = "传感器与风扇", battery = "电池与功耗", developer = "开发者"
        case sampling = "采样与进程", rules = "通知与规则", data = "历史与配置"
        var id: Self { self }
        var module: MonitorSection? {
            switch self {
            case .cpu: return .cpu
            case .memory: return .memory
            case .disk: return .disk
            case .network: return .network
            case .system: return .system
            case .battery: return .battery
            default: return nil
            }
        }
        var symbol: String {
            switch self {
            case .global: return "gearshape"
            case .modules: return "rectangle.split.3x1"
            case .menu: return "menubar.rectangle"
            case .sampling: return "waveform.path.ecg"
            case .rules: return "bell"
            case .data: return "clock.arrow.circlepath"
            case .developer: return "chevron.left.forwardslash.chevron.right"
            default: return module?.symbol ?? "circle"
            }
        }
        var keywords: String {
            switch self {
            case .global: return "软件更新 版本 登录 启动 自启 刷新 图表 颜色 主题 深色 浅色 权限"
            case .menu: return "组件 模板 预览 条件 排序 间距 宽度 标签 字体"
            case .modules: return "显示模块 排列 面板 悬停 滚轮 开关 分隔线"
            case .cpu: return "核心 负载 系统 用户 频率"
            case .memory: return "交换空间 内存压力 Swap RAM"
            case .disk: return "硬盘 容量 剩余 存储 卷 别名 SSD 外接 空间"
            case .network: return "代理 网卡 公网 IP 流量 网速 上传 下载"
            case .system: return "温度 调速 RPM 摄氏 华氏"
            case .battery: return "外设 电量 充电 电源 健康 续航"
            case .developer: return "Docker JVM 端口 服务 Kubernetes"
            case .sampling: return "节能 进程 排名 排序 PID 更新频率 刷新 性能"
            case .rules: return "异常 提醒 阈值 电量 断网 冷却 权限"
            case .data: return "备份 导出 导入 预设 还原 数据库"
            }
        }
    }

    @ObservedObject var store: MonitorStore
    let change: (DisplayPreferences) -> Void
    let theme: (String) -> Void
    let login: () -> Void
    let developer: (DeveloperMode) -> Void
    @State var page: Page = .global
    @State private var search = ""
    @AppStorage("PulseBar.docker.watch") private var watch = false
    @AppStorage("PulseBar.docker.engine") private var engine = LocalDocker.preferred
    @AppStorage(DevPref.cpu) private var developerCPU = 80
    @AppStorage(DevPref.memory) private var developerMemory = 500
    @AppStorage(DevPref.threads) private var developerThreads = 100
    @AppStorage(DevPref.disk) private var developerDisk = 10
    @State private var previous: DisplayPreferences?
    @State private var message = ""
    @AppStorage("PulseBar.appearance") private var appearance = "dark"
    @AppStorage("PulseBar.network.autoIP") private var autoIP = false
    @AppStorage("PulseBar.favoriteSettings") private var favorite = ""
    private var style: StudioOptions { store.style }

    private func preference<T>(_ path: WritableKeyPath<DisplayPreferences, T>) -> Binding<T> {
        Binding(get: { store.display[keyPath: path] }, set: { value in
            var next = store.display
            next[keyPath: path] = value
            change(next)
        })
    }
    private func field<T>(_ path: WritableKeyPath<StudioOptions,T>) -> Binding<T> {
        preference((\DisplayPreferences.options).appending(path: path))
    }
    private var favorites: [Page] { favorite.split(separator: "|").compactMap { Page(rawValue: String($0)) } }
    private var results: [Page] {
        Page.allCases.filter { ($0.rawValue + " " + $0.keywords).localizedCaseInsensitiveContains(search) }
    }
    private func group(_ name: String, _ pages: [Page]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                .padding(.leading, 10).padding(.top, 10).padding(.bottom, 3)
            ForEach(pages) { item in
                Button { page = item } label: {
                    HStack(spacing: 9) {
                        Image(systemName: item.symbol).frame(width: 18)
                            .foregroundStyle(item == page ? Color.accentColor : .secondary)
                        Text(item.rawValue).lineLimit(1)
                        Spacer()
                        if let module = item.module {
                            Circle().fill(store.display.panel.contains(module) || store.display.menu.contains(module) ? Color.accentColor.opacity(0.72) : .secondary.opacity(0.2)).frame(width: 5,height: 5)
                        }
                    }.padding(.horizontal,10).frame(height: 31)
                        .background(Color.accentColor.opacity(item == page ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(item.rawValue)
            }
        }
    }
    private var sidebar: some View {
        VStack(spacing: 8) {
            HStack {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 30, height: 30)
                Text("PulseBar").font(.system(size: 16, weight: .semibold))
                Spacer()
            }.padding(.leading, 4)
            TextField("搜索设置", text: $search).textFieldStyle(.roundedBorder)
                .onSubmit { if let first = results.first { page = first } }
            ScrollView {
                VStack(spacing: 3) {
                    if search.isEmpty {
                        if !favorites.isEmpty { group("常用", favorites) }
                        group("布局", [.global, .menu, .modules])
                        group("监控模块", [.cpu, .memory, .disk, .network, .system, .battery, .developer])
                        group("系统", [.sampling, .rules, .data])
                    } else { group(results.isEmpty ? "未找到设置" : "搜索结果", results) }
                }
            }
        }.padding(12).frame(width: 198).background(.bar)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .onReceive(NotificationCenter.default.publisher(for: .showFanSettings)) { _ in
                    search = ""
                    page = .system
                }
            Divider()
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: page.symbol).foregroundStyle(Color.accentColor)
                    Text(page.rawValue).font(.system(size: 19, weight: .semibold))
                    Button {
                        var list = favorites
                        if list.contains(page) { list.removeAll { $0 == page } } else { list.append(page) }
                        favorite = list.map(\.rawValue).joined(separator: "|")
                    } label: {
                        Image(systemName: favorites.contains(page) ? "star.fill" : "star")
                            .foregroundStyle(favorites.contains(page) ? Color.orange : .secondary)
                    }.buttonStyle(.plain).help("收藏或取消收藏本页")
                    Spacer()
                    if let module = page.module {
                        visible(module, \.menu, "菜单栏")
                        visible(module, \.panel, "总览")
                    } else {
                        Label("自动保存", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary)
                    }
                }.toggleStyle(.switch).controlSize(.small).padding(.horizontal, 22).frame(height: 60)
                Divider()
                if page == .menu {
                    MenuPreview(store: store).padding(.horizontal, 22).padding(.top, 8)
                    ScrollView {
                        MenuEditor(store: store, change: change)
                            .padding(.horizontal, 22).padding(.vertical, 12)
                    }.toggleStyle(.switch).controlSize(.small)
                } else {
                    Form {
                        content
                    }.formStyle(.grouped).toggleStyle(.switch).controlSize(.small).id(page)
                }
            }
        }.frame(minWidth: 780, idealWidth: 880, minHeight: 510, idealHeight: 620)
    }

    @ViewBuilder private var content: some View {
        if let module = page.module {
            Section {
                HStack(spacing: 24) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("总览预览", systemImage: "eye").font(.headline)
                        Text(store.display.panel.contains(module) ? "实时数据" : "已从总览隐藏").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    OverviewReading(store: store, section: module)
                        .frame(width: store.panelWidth - 58).padding(.horizontal, 14).padding(.vertical, 10)
                        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
                    Spacer()
                }.padding(.vertical, 3)
            }
        }
        switch page {
        case .global: global
        case .menu: EmptyView()
        case .modules: layoutOptions
        case .disk: DiskOptionsView(store: store, change: change)
        case .developer: developerOptions
        case .sampling: SamplingOptionsView(store: store, change: change)
        case .rules: RuleSettings(options: field(\.rules))
        case .data: dataSettings
        default: moduleContent
        }
        if let module = page.module {
            Section("详情") {
                Toggle("显示历史图", isOn: Binding(get: { !style.hideCharts.contains(module) }, set: { on in
                    var next = store.display
                    if on { next.options.hideCharts.remove(module) } else { next.options.hideCharts.insert(module) }
                    change(next)
                }))
                HStack {
                    Button("编辑菜单栏组件") { page = .menu }
                    Button("调整采样间隔") { page = .sampling }
                    Button("设置通知") { page = .rules }
                }
            }
        }
    }

    private func visible(_ item: MonitorSection, _ path: WritableKeyPath<DisplayPreferences, Set<MonitorSection>>, _ title: String) -> some View {
        let set = store.display[keyPath: path]
        return Toggle(title, isOn: Binding(get: { set.contains(item) }, set: { enabled in
            preference(path).wrappedValue = enabled ? set.union([item]) : set.subtracting([item])
        })).disabled(set.count == 1 && set.contains(item)).accessibilityLabel(item.title + title)
    }

    private func move(_ source: MonitorSection, to target: MonitorSection) {
        var list = style.order
        guard let a = list.firstIndex(of: source), let b = list.firstIndex(of: target), a != b else { return }
        list.insert(list.remove(at: a), at: b)
        field(\.order).wrappedValue = list
    }
    @ViewBuilder private var layoutOptions: some View {
        Section {
            ForEach(style.order) { item in
                HStack {
                    Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                        .padding(4).contentShape(Rectangle()).draggable("pulse-section-" + item.rawValue)
                    Image(systemName: item.symbol).frame(width: 20).foregroundStyle(item.color)
                    Text(item.title)
                    Spacer()
                    if item == .developer {
                        Button(store.developerEnabled ? "已开启 · 设置" : "未开启 · 设置") { page = .developer }
                    } else {
                        visible(item, \.menu, "菜单栏").frame(width: 92)
                        visible(item, \.panel, "总览").frame(width: 84)
                    }
                    HStack(spacing: 8) {
                        ForEach([-1,1], id: \.self) { offset in
                            let i = (style.order.firstIndex(of: item) ?? 0) + offset
                            Button { if style.order.indices.contains(i) { move(item, to: style.order[i]) } } label: {
                                Image(systemName: offset < 0 ? "chevron.up" : "chevron.down")
                            }.disabled(!style.order.indices.contains(i))
                        }
                    }.buttonStyle(.borderless).padding(.leading, 8)
                }.frame(height: 24).contentShape(Rectangle())
                    .dropDestination(for: String.self) { data, _ in
                        guard let raw = data.first, let source = style.order.first(where: { raw == "pulse-section-" + $0.rawValue }) else { return false }
                        move(source, to: item)
                        return true
                    }
            }
        } header: { Text("拖动左侧手柄调整总览顺序") }
          footer: { Text("每列至少保留一项。隐藏只影响显示，历史记录继续采样。") }
        Section("外观与操作") {
            Picker("面板宽度", selection: field(\.width)) {
                ForEach([272,300,336], id: \.self) { Text("\($0) pt").tag($0) }
            }.pickerStyle(.segmented)
            Toggle("显示模块图标", isOn: field(\.showIcons))
            Toggle("显示分隔线", isOn: field(\.dividers))
            Toggle("鼠标悬停切换详情", isOn: field(\.hover))
            Toggle("滚轮切换模块 · 内容超出屏幕时改为滚动", isOn: field(\.wheel))
            Button("恢复默认顺序") { field(\.order).wrappedValue = MonitorSection.allCases }
        }
    }
    private func choice(_ title: String, _ path: WritableKeyPath<StudioOptions, String>, _ items: [String]) -> some View {
        Picker(title, selection: field(path)) {
            ForEach(items, id: \.self) { Text($0).tag($0) }
        }
    }

    @ViewBuilder private var moduleContent: some View {
        switch page {
        case .cpu:
            Section("总览") {
                choice("主指标", \.cpuMetric, ["总使用率","用户 / 系统","1 分钟负载","GPU 占用"])
                choice("右上角", \.cpuAccessory, ["GPU","温度","芯片功耗","隐藏"])
                Toggle("显示使用率曲线", isOn: field(\.cpuGraph))
            }
            Section("CPU 与 GPU 详情") {
                choice("启动时的标签", \.cpuStart, ["默认概览"] + CPUTab.allCases.map(\.rawValue))
                choice("概览核心列表", \.coreFilter, ["全部","性能核","能效核"])
                Toggle("用不同颜色区分性能核和能效核", isOn: field(\.coreColors))
            }
        case .memory:
            Section("内存") {
                choice("总览指标", \.memoryMetric, ["已用 / 总量","剩余容量","使用比例","交换空间"])
                Toggle("显示内存压力", isOn: field(\.memoryPressure))
                Toggle("在详情显示内存构成", isOn: field(\.composition))
            }
        case .network:
            Section {
                Picker("实时网速来源", selection: field(\.interface)) {
                    Text("自动 · 主网卡").tag("")
                    ForEach(interfaces, id: \.self) { Text($0).tag($0) }
                }
                Picker("总览速率单位", selection: field(\.networkBits)) {
                    Text("字节 B/s").tag(false)
                    Text("比特 b/s").tag(true)
                }.pickerStyle(.segmented)
                Toggle("上传在前", isOn: field(\.uploadFirst))
                Toggle("自动模式下显示网速曲线", isOn: field(\.networkGraph))
                choice("启动时的标签", \.networkStart, ["默认概览"] + NetworkTab.allCases.map(\.rawValue))
            } footer: { Text("选择网卡影响总览和菜单栏实时值。详情、历史及累计流量仍跟随主网卡。") }
            Section {
                Toggle("自动查询公网出口", isOn: $autoIP)
            } footer: { Text("仅在网络概览或代理页每 30 分钟查询一次。依次尝试 IPinfo、IPWho.is、ipapi.co、ipify，服务可见出口地址。网络质量检测仍需手动开始。") }
        case .system:
            Section {
                FanControlView(client: store.fanControl, temperatures: store.sensors.temperatures, readings: store.sensors).padding(.vertical, 6)
            }
            Section("温度与风扇") {
                Picker("主温度", selection: field(\.sensor)) {
                    Text("CPU 平均温度").tag("")
                    Text("CPU 最高温度").tag("max")
                    ForEach(store.sensors.temperatures) { s in Text(style.sensorName(s)).tag(s.id) }
                    if !["","max"].contains(style.sensor) && !store.sensors.temperatures.contains(where: { $0.id == style.sensor }) {
                        Text("暂不可用 · " + style.sensor).tag(style.sensor)
                    }
                }
                Picker("实时温度单位", selection: field(\.fahrenheit)) {
                    Text("摄氏 °C").tag(false)
                    Text("华氏 °F").tag(true)
                }.pickerStyle(.segmented)
                choice("总览风扇", \.fanSummary, ["全部转速","最高转速","隐藏"])
            }
            Section {
                ForEach(store.sensors.temperatures) { sensor in
                    HStack {
                        Text(sensor.id).monospaced().foregroundStyle(.secondary).frame(width: 55)
                        Text(sensor.name).frame(width: 140,alignment: .leading).lineLimit(1)
                        TextField("别名", text: Binding(get: { style.sensorNames[sensor.id] ?? "" }, set: { name in
                            var next = store.display
                            next.options.sensorNames[sensor.id] = String(name.prefix(32))
                            change(next)
                        })).labelsHidden().textFieldStyle(.roundedBorder)
                        Text(style.temperature(sensor.value)).monospacedDigit().frame(width: 70)
                        Toggle("详情", isOn: Binding(get: { !style.hiddenSensors.contains(sensor.id) }, set: { on in
                            var next = store.display
                            if on { next.options.hiddenSensors.remove(sensor.id) } else { next.options.hiddenSensors.insert(sensor.id) }
                            change(next)
                        })).frame(width: 78)
                    }
                }
            } header: { Text("传感器别名与详情可见性") } footer: { Text("历史曲线和提醒使用摄氏度。清空别名可恢复原名。") }
        case .battery:
            Section("电源") {
                choice("总览右侧", \.batteryMetric, ["供电状态","整机功耗","健康度","剩余时间"])
                Toggle("在详情显示外设电量", isOn: field(\.peripherals))
                Toggle("使用电池时降低采样频率", isOn: field(\.sampling.saveOnBattery))
            }
        default: EmptyView()
        }
    }

    private var interfaces: [String] {
        Set((store.snapshot?.links.interfaces.map(\.id) ?? []) + [style.interface]).filter { !$0.isEmpty }.sorted()
    }

    private func replace(_ value: DisplayPreferences) {
        previous = store.display
        change(value)
    }

    @ViewBuilder private var dataSettings: some View {
        Section("系统历史") {
            Picker("启动时的图表范围", selection: field(\.historySeconds)) {
                ForEach(HistoryRange.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
            }
            LabeledContent("写入状态", value: store.history.saved ? "正常" : "未能写入")
            if let process = store.processes.first(where: { $0.identity.pid == ProcessInfo.processInfo.processIdentifier && $0.hasResourceAccess }) {
                LabeledContent("PulseBar · 整机 CPU", value: Format.percent(process.cpuPercent, decimals: 2))
                LabeledContent("物理占用 / 常驻内存 (RSS)", value:
                    (process.footprint.map { String(format: "%.1f MiB", Double($0) / 1048576) } ?? "—")
                    + String(format: " / %.1f MiB", Double(process.residentBytes) / 1048576))
                if let written = process.diskWritten { LabeledContent("本次启动写入", value: Format.capacity(written)) }
            }
            Button("在 Finder 中显示历史数据库") { NSWorkspace.shared.activateFileViewerSelecting([MetricHistory.localURL]) }
        }
        Section {
            HStack {
                ForEach(["极简","日常","性能","存储"], id: \.self) { preset in
                    Button(preset) {
                        var next = store.display
                        next.options.menuBar = MenuOptions()
                        next.options.order = MonitorSection.allCases
                        switch preset {
                        case "极简": next.menu = [.cpu, .network]; next.panel = [.cpu, .memory, .network]
                        case "性能": next.menu = [.cpu, .memory, .system]; next.panel = [.cpu, .system, .memory, .battery]
                        case "存储":
                            next.menu = [.disk, .network]; next.panel = [.disk, .network, .memory]
                            next.options.order = [.disk, .network, .memory, .cpu, .system, .battery, .developer]
                            next.options.menuBar.widgets = store.shownVolumes.prefix(6).map { v in
                                var widget = MenuWidget(.disk)
                                widget.device = v.key
                                widget.style = .free
                                return widget
                            }
                        default: next.menu = DisplayPreferences.combined; next.panel = Set(DisplayPreferences.items)
                        }
                        replace(next)
                    }
                }
                Spacer()
                if let previous { Button("撤销替换") { change(previous); self.previous = nil } }
            }
        } header: { Text("布局预设") } footer: { Text("预设会替换菜单栏组件和总览布局，保留设备、采样与开发者设置。存储预设在菜单栏放入前六个卷，总览不限制卷数。") }
        Section {
            HStack {
                Button("导出配置…") { exportProfile() }
                Button("导入配置…") { importProfile() }
                Spacer()
                Button("恢复显示和采样默认值") { replace(DisplayPreferences()) }
            }
            if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
        } header: { Text("本地配置文件") } footer: {
            Text("文件包含显示、设备标识与别名、采样和提醒规则。历史数据、开发者设置、外观主题、联网许可、系统权限和风扇控制均不随文件迁移。")
        }
    }

    private func exportProfile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "PulseBar.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(store.display).write(to: url, options: .atomic)
            message = "已导出 " + url.lastPathComponent
        } catch { message = error.localizedDescription }
    }
    private func importProfile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: 1_048_577) ?? Data()
            guard data.count <= 1_048_576 else { message = "配置文件超过 1 MB"; return }
            let next = try JSONDecoder().decode(DisplayPreferences.self, from: data)
            guard next.validProfile else { message = "配置无效，已保留原设置"; return }
            replace(next)
            message = "已导入 " + url.lastPathComponent
        } catch { message = "无法读取配置，已保留原设置" }
    }

    @ViewBuilder private var global: some View {
        Section { MenuPreview(store: store) }
        Section("外观") {
            Picker("面板主题", selection: Binding(get: { appearance }, set: theme)) {
                Text("跟随系统").tag("system")
                Text("浅色").tag("light")
                Text("深色").tag("dark")
            }.pickerStyle(.segmented)
            HStack {
                Text("图表颜色")
                Spacer()
                ForEach(GraphTint.allCases, id: \.self) { tint in
                    Button { preference(\.tint).wrappedValue = tint } label: {
                        Circle().fill(Color(nsColor: tint.ink)).frame(width: 20, height: 20)
                            .overlay { if tint == store.display.tint { Image(systemName: "checkmark").bold().foregroundStyle(.white) } }
                    }.buttonStyle(.plain).help(tint.rawValue).accessibilityLabel(tint.rawValue)
                }
            }
        }
        Section {
            Picker("界面刷新", selection: preference(\.seconds)) {
                ForEach([1,2,5], id: \.self) { Text("每 \($0) 秒").tag($0) }
            }.pickerStyle(.segmented)
            let action = LoginAction(status: SMAppService.mainApp.status)
            if action == .approve {
                Button(action.title, action: login)
            } else {
                Toggle("登录时启动", isOn: Binding(get: { action == .disable }, set: { _ in login() }))
            }
        } footer: {
            Text("刷新间隔适用于菜单栏与面板，历史采样保持不变。默认蓝色保留各模块配色，其他颜色用于菜单栏与历史主曲线。")
        }
        UpdateSettings()
        Section("系统权限") {
            HStack {
                Button("登录项与后台服务 ↗") { SMAppService.openSystemSettingsLoginItems() }
                Button("通知授权") { page = .rules }
                Button("风扇辅助服务") { page = .system }
            }
            if let wifi = store.snapshot?.links.wifi { WiFiNameView(interface: wifi.interface) }
        }
    }

    @ViewBuilder private var developerOptions: some View {
        Section {
            Toggle("开发者模式", isOn: Binding(get: { store.developerEnabled }, set: { enabled in
                var mode = store.developerMode
                mode.enabled = enabled
                developer(mode)
            }))
        }
        if store.developerEnabled {
            if store.developerMode.includes(.docker) {
                Section("本地容器") {
                    Picker("Docker 引擎", selection: $engine) {
                        ForEach(LocalDocker.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("后台检查容器状态 · 需启用异常检测", isOn: $watch)
                        .disabled(!store.developerMode.includes(.alerts))
                }
            }
            if store.developerMode.includes(.alerts) {
                Section("开发者面板异常阈值") {
                    Stepper("CPU 持续 1 分钟 · 单核 \(developerCPU)%", value: $developerCPU, in: 10...500, step: 10)
                    Stepper("10 分钟内存增长 · \(developerMemory) MiB", value: $developerMemory, in: 50...10000, step: 50)
                    Stepper("10 分钟线程增长 · \(developerThreads) 个", value: $developerThreads, in: 10...1000, step: 10)
                    Stepper("启动盘剩余低于 \(developerDisk)%", value: $developerDisk, in: 1...50)
                }
            }
            Section("面板与采集") {
                ForEach(DeveloperModule.allCases, id: \.self) { module in
                    Toggle(module.title, isOn: Binding(get: { store.developerMode.includes(module) }, set: { _ in
                        var mode = store.developerMode
                        mode.toggle(module)
                        developer(mode)
                    })).disabled(!store.developerMode.canToggle(module))
                }
            }
        }
    }
}
