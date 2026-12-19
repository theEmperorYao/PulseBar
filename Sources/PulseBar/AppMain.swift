import AppKit
import SwiftUI
import ServiceManagement
import Foundation
import MonitorCore
import FanControlIPC

@main
@MainActor
struct PulseBarMain {
    static func main() {
        if CommandLine.arguments.contains("--diagnostics") {
            diagnostics()
            return
        }
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }

    private static func diagnostics() {
        struct Report: Encodable {
            let snapshot: SystemSnapshot
            let sensors: SensorReading
            let processCount: Int
            let gpu: GPUReading
            let fanAuthorization: String
        }
        let system = SystemSampler()
        let processes = ProcessSampler()
        let sensors = SensorSampler()
        _ = system.sample()
        _ = processes.sample()
        Thread.sleep(forTimeInterval: 1.05)
        let snapshot = system.sample()
        let count = processes.sample().count
        let reading = sensors.sample()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(Report(snapshot: snapshot, sensors: reading, processCount: count,
                                                 gpu: GPUSampler().sample(), fanAuthorization: FanControlClient().authorization.rawValue))
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data("\n".utf8))
        } catch {
            FileHandle.standardError.write(Data("PulseBar diagnostics failed: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var preferences: NSWindow?
    private var store: MonitorStore!
    private var heavyPower = false
    private var sensorRanges: [Range<CGFloat>] = []
    private var statusItem: NSStatusItem!
    private var coordinator: PanelCoordinator!
    private let defaults = UserDefaults.standard
    private let themeKey = "PulseBar.appearance"
    private let firstRunKey = "PulseBar.hasLaunched"

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureApplicationMenu()
        SoftwareUpdates.shared.start()
        applyTheme(defaults.string(forKey: themeKey) ?? "dark")
        let mode = DeveloperMode(defaults: defaults, previouslyLaunched: defaults.bool(forKey: firstRunKey))
        store = MonitorStore(archiveURL: MetricHistory.localURL, developerMode: mode)
        store.display = DisplayPreferences.load(defaults)
        if let tab = CPUTab(rawValue: store.style.cpuStart) { store.cpuTab = tab }
        if let tab = NetworkTab(rawValue: store.style.networkStart) { store.networkTab = tab }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = StatusItemRenderer.image(cores: [], usage: nil, layout: statusLayout, appearance: button.effectiveAppearance)
            button.imagePosition = .imageOnly
            button.title = ""
            button.target = self
            button.action = #selector(statusClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("PulseBar 系统监控")
            button.toolTip = "PulseBar · 点击查看系统概览，右键打开菜单"
        }
        coordinator = PanelCoordinator(store: store, statusItem: statusItem)
        coordinator.showSettings = { [weak self] in self?.showSettings() }
        coordinator.showFanSettings = { [weak self] in self?.showFanSettings() }
        coordinator.showMenu = { [weak self] in self?.openStatusMenu() }
        store.onSample = { [weak self] in self?.updateStatus() }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(sleeping), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(waking), name: NSWorkspace.didWakeNotification, object: nil)
        store.start()

        let arguments = CommandLine.arguments
        let firstRun = !defaults.bool(forKey: firstRunKey)
        defaults.set(true, forKey: firstRunKey)
        if arguments.contains("--settings") { showSettings(); return }
        if firstRun || arguments.contains("--dev") || arguments.contains("--show") || arguments.contains("--detail") || arguments.contains("--tab") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.showLaunchDestination(arguments)
            }
        }
    }

    @objc private func sleeping(_ note: Notification) { store.stop() }
    @objc private func waking(_ note: Notification) { store.resumeAfterSleep() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) { store?.stop() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private func showLaunchDestination(_ arguments: [String]) {
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        if let tab = value(after: "--tab") {
            switch tab {
            case "cores": store.cpuTab = .cores
            case "energy": store.cpuTab = .energy
            case "gpu": store.cpuTab = .gpu
            case "processes": store.cpuTab = .processes
            default: store.cpuTab = .overview
            }
        }
        if let dev = value(after: "--dev"), let tab = DeveloperTab(rawValue: dev), store.developerTabs.contains(tab) {
            store.developerTab = tab
            coordinator.showDetail(.developer, focus: true)
        } else if let rawSection = value(after: "--detail") {
            let section = rawSection == "sensors" ? MonitorSection.system : MonitorSection(rawValue: rawSection)
            if section == .developer && !store.developerEnabled { coordinator.showOverview() }
            else { coordinator.showDetail(section ?? .cpu, focus: true) }
        } else if value(after: "--tab") != nil {
            coordinator.showDetail(.cpu, focus: true)
        } else {
            coordinator.showOverview()
        }
    }

    private func updateStatus() {
        guard let snapshot = store.snapshot, let button = statusItem.button else { return }
        let watts = snapshot.chip.watts["Chip"]
        heavyPower = (watts ?? 0) >= (heavyPower ? 25 : 30)
        func render(selected: Bool) -> NSImage {
            StatusItemRenderer.render(store: store, appearance: button.effectiveAppearance, selected: selected, heavyPower: heavyPower) {
                self.sensorRanges = $0
            }
        }
        button.image = render(selected: false)
        let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        button.alternateImage = dark ? button.image : render(selected: true)
        let summary = (button.image?.accessibilityDescription ?? "").replacingOccurrences(of: "磁盘可用", with: store.diskName + "可用")
        button.toolTip = "PulseBar\n" + summary.replacingOccurrences(of: "，", with: "\n") +
            (sensorRanges.isEmpty ? "" : "\n点击温度或风扇直接调速") + "\n点击查看总览 · 右键打开菜单"
        button.setAccessibilityValue(summary)
    }

    @objc private func checkUpdates() { SoftwareUpdates.shared.check() }

    @objc private func showFanSettings() {
        if preferences == nil { openSettings(page: .system) }
        else {
            showSettings()
            NotificationCenter.default.post(name: .showFanSettings, object: store)
        }
    }
    @objc private func showSettings() { openSettings(page: .global) }

    private func openSettings(page: PreferencesView.Page) {
        coordinator.hideAll()
        if preferences == nil {
            let view = PreferencesView(store: store, change: { [weak self] in self?.applyDisplay($0) },
                theme: { [weak self] in self?.changeTheme($0) }, login: { [weak self] in self?.toggleLogin() },
                developer: { [weak self] in self?.changeDeveloper($0) }, page: page)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "PulseBar 设置"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 880, height: 620))
            window.contentMinSize = NSSize(width: 780, height: 510)
            window.setFrameAutosaveName("PulseBar.Settings")
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            preferences = window
        }
        store.settingsVisible = true
        NSApp.activate(ignoringOtherApps: true)
        preferences?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        store.settingsVisible = false
        preferences?.delegate = nil
        preferences?.contentViewController = nil
        preferences = nil
        coordinator.scheduleUnload()
    }

    private func changeDeveloper(_ mode: DeveloperMode) {
        mode.save(to: defaults)
        store.applyDeveloperMode(mode)
        coordinator.resizeOverview()
    }

    private func applyDisplay(_ value: DisplayPreferences) {
        guard value.validProfile else { return }
        if value.options.cpuStart != store.style.cpuStart, let tab = CPUTab(rawValue: value.options.cpuStart) { store.cpuTab = tab }
        if value.options.networkStart != store.style.networkStart, let tab = NetworkTab(rawValue: value.options.networkStart) { store.networkTab = tab }
        store.display = value
        value.save(defaults)
        coordinator.resizeOverview()
        updateStatus()
    }

    @objc private func statusClicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            openStatusMenu()
        } else if let event = NSApp.currentEvent, event.type == .leftMouseUp,
                  let image = sender.image, !sensorRanges.isEmpty {
            let x = sender.convert(event.locationInWindow, from: nil).x - (sender.bounds.width - image.size.width) / 2
            if sensorRanges.contains(where: { $0.contains(x) }) {
                coordinator.toggleSensors()
            } else { coordinator.toggle() }
        } else {
            coordinator.toggle()
        }
    }

    private func openStatusMenu() {
        guard let button = statusItem.button else { return }
        let menu = NSMenu(title: "PulseBar")
        let heading = NSMenuItem(title: "PulseBar", action: nil, keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(heading)
        menu.addItem(.separator())
        addItem("系统概览", action: #selector(showOverview), to: menu)
        if store.visibleSections.contains(.cpu) {
            addItem("每核 CPU", action: #selector(showCores), to: menu)
            addItem("芯片功耗", action: #selector(showEnergy), to: menu)
            addItem("GPU 监控", action: #selector(showGPU), to: menu)
            addItem("进程管理", action: #selector(showProcesses), to: menu)
        }
        if store.developerEnabled { addItem("开发者", action: #selector(showDeveloper), to: menu) }
        if store.visibleSections.contains(.system) { addItem("传感器", action: #selector(showSensors), to: menu) }
        menu.addItem(.separator())
        let fanItem = NSMenuItem(title: "风扇调速", action: nil, keyEquivalent: "")
        let fanMenu = NSMenu(title: "风扇调速")
        let sets = FanSpeedSet.decode(defaults.data(forKey: FanSpeedSet.storageKey) ?? Data())
        fanMenu.autoenablesItems = false
        let controls = NSMenuItem()
        controls.isEnabled = true
        let host = NSHostingView(rootView: FanSpeedMenu(client: store.fanControl, sets: sets))
        let rows = max(2, store.fanControl.status?.fans.count ?? store.sensors.fans.count)
        host.sizingOptions = []
        host.frame.size = NSSize(width: 330, height: 88 + 68 * rows + (sets.isEmpty ? 0 : 28 + 32 * sets.count))
        controls.view = host
        fanMenu.addItem(controls)
        fanMenu.addItem(.separator())
        addItem("风扇设置…", action: #selector(showFanSettings), to: fanMenu)
        fanItem.submenu = fanMenu
        menu.addItem(fanItem)
        addItem("设置…", action: #selector(showSettings), to: menu, key: ",")
        if SoftwareUpdates.shared.ready { addItem("检查更新…", action: #selector(checkUpdates), to: menu) }
        addDeveloperSettings(to: menu)
        let login = LoginAction(status: SMAppService.mainApp.status)
        let loginItem = NSMenuItem(title: login.title, action: #selector(toggleLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = login == .disable ? .on : (login == .approve ? .mixed : .off)
        menu.addItem(loginItem)
        let appearanceItem = NSMenuItem(title: "外观", action: nil, keyEquivalent: "")
        let appearance = NSMenu(title: "外观")
        let selected = defaults.string(forKey: themeKey) ?? "dark"
        for (title, value) in [("深色", "dark"), ("浅色", "light"), ("跟随系统", "system")] {
            let item = NSMenuItem(title: title, action: #selector(themeSelected(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = value
            item.state = selected == value ? .on : .off
            appearance.addItem(item)
        }
        appearanceItem.submenu = appearance
        menu.addItem(appearanceItem)
        menu.addItem(.separator())
        addItem("退出 PulseBar", action: #selector(quit), to: menu, key: "q")
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY - 4), in: button)
    }

    private func addItem(_ title: String, action: Selector, to menu: NSMenu, key: String = "") {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
    }

    private func addDeveloperSettings(to menu: NSMenu) {
        let mode = store.developerMode
        let master = NSMenuItem(title: "开发者模式", action: #selector(toggleDeveloperMode), keyEquivalent: "")
        master.target = self
        master.state = mode.enabled ? .on : .off
        master.toolTip = "关闭后隐藏开发者入口并暂停专属采集，保留设置和记录"
        menu.addItem(master)
        guard mode.enabled else { return }

        let settings = NSMenuItem(title: "开发者模块", action: nil, keyEquivalent: "")
        let modules = NSMenu(title: settings.title)
        modules.autoenablesItems = false
        for module in DeveloperModule.allCases {
            let item = NSMenuItem(title: module.title, action: #selector(toggleDeveloperModule(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = module.rawValue
            item.state = mode.includes(module) ? .on : .off
            item.isEnabled = mode.canToggle(module)
            if !item.isEnabled { item.toolTip = "至少保留一个模块，关闭全部请取消开发者模式" }
            modules.addItem(item)
        }
        settings.submenu = modules
        menu.addItem(settings)
    }

    @objc private func toggleDeveloperMode() {
        var mode = store.developerMode
        mode.enabled.toggle()
        changeDeveloper(mode)
    }

    @objc private func toggleDeveloperModule(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let module = DeveloperModule(rawValue: raw) else { return }
        var mode = store.developerMode
        mode.toggle(module)
        changeDeveloper(mode)
    }

    @objc private func showOverview() { coordinator.showOverview() }
    @objc private func showCores() {
        store.cpuTab = .cores
        coordinator.showDetail(.cpu, focus: true)
    }
    @objc private func showDeveloper() { coordinator.showDetail(.developer, focus: true) }
    @objc private func showProcesses() {
        store.showProcesses()
        coordinator.showDetail(.cpu, focus: true)
    }
    @objc private func showEnergy() {
        store.cpuTab = .energy
        coordinator.showDetail(.cpu, focus: true)
    }
    @objc private func showGPU() {
        store.cpuTab = .gpu
        coordinator.showDetail(.cpu, focus: true)
    }
    @objc private func showSensors() { coordinator.showDetail(.system, focus: true) }
    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            switch LoginAction(status: service.status) {
            case .enable: try service.register()
            case .disable: try service.unregister()
            case .approve: SMAppService.openSystemSettingsLoginItems(); return
            }
            if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch {
            if service.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
                return
            }
            let alert = NSAlert()
            alert.messageText = "无法更改登录时启动设置"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "打开登录项设置")
            alert.addButton(withTitle: "关闭")
            if alert.runModal() == .alertFirstButtonReturn { SMAppService.openSystemSettingsLoginItems() }
        }
    }
    @objc private func quit() { NSApp.terminate(nil) }
    private var statusLayout: StatusItemRenderer.Layout {
        StatusItemRenderer.Layout(items: store.display.menu)
    }

    @objc private func themeSelected(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        changeTheme(value)
    }

    private func changeTheme(_ value: String) {
        defaults.set(value, forKey: themeKey)
        applyTheme(value)
    }

    private func applyTheme(_ value: String) {
        switch value {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "system": NSApp.appearance = nil
        default: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    private func configureApplicationMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "PulseBar")
        let quit = NSMenuItem(title: "退出 PulseBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        addItem("风扇调速…", action: #selector(showFanSettings), to: appMenu)
        addItem("设置…", action: #selector(showSettings), to: appMenu, key: ",")
        appMenu.addItem(quit)
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "编辑")
        for (title, action, key) in [
            ("全选", #selector(NSText.selectAll(_:)), "a"),
            ("复制", #selector(NSText.copy(_:)), "c"),
            ("剪切", #selector(NSText.cut(_:)), "x"),
            ("粘贴", #selector(NSText.paste(_:)), "v")
        ] {
            edit.addItem(NSMenuItem(title: title, action: action, keyEquivalent: key))
        }
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }
}

enum LoginAction {
    case enable, disable, approve

    init(status: SMAppService.Status) {
        switch status {
        case .enabled: self = .disable
        case .requiresApproval: self = .approve
        default: self = .enable
        }
    }

    var title: String { self == .approve ? "登录时启动 · 前往批准…" : "登录时启动" }
}
