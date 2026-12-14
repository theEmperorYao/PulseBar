import SwiftUI
import UserNotifications
import MonitorCore

struct RuleOptions: Codable, Equatable {
    var cpu = false, memory = false, temperature = false, battery = false, disk = false, offline = false
    var cpuLimit = 90, memoryLimit = 90, temperatureLimit = 90, batteryLimit = 15
    var delay = 30, cooldown = 30
    var recovery = true
    var sound = false
    var enabled: Bool { cpu || memory || temperature || battery || disk || offline }
    var isValid: Bool {
        [cpuLimit, memoryLimit, batteryLimit].allSatisfy { (1...100).contains($0) } &&
        (40...110).contains(temperatureLimit) && [5, 10, 30, 60, 300].contains(delay)
            && [1, 5, 15, 30, 60].contains(cooldown)
    }
}

struct RuleTimer {
    private var start: TimeInterval?
    private var notified = false
    private var last = -Double.infinity
    enum Event { case alert, recovery }
    mutating func evaluate(_ condition: Bool?, now: TimeInterval, options: RuleOptions) -> Event? {
        guard let condition else { start = nil; return nil }
        if !condition {
            start = nil
            defer { notified = false }
            return notified && options.recovery ? .recovery : nil
        }
        if start == nil { start = now }
        guard !notified, now - (start ?? now) >= Double(options.delay),
              now - last >= Double(options.cooldown * 60) else { return nil }
        last = now
        notified = true
        return .alert
    }
}

@MainActor final class ResourceRules {
    private var timers: [String: RuleTimer] = [:]
    private var previous: RuleOptions?
    private var previousLimits = [String: DiskOptions.Limit]()
    func reset() { timers.removeAll() }

    func update(_ store: MonitorStore) {
        let options = store.style.rules
        guard let s = store.snapshot, options.enabled, UserDefaults.standard.bool(forKey: "PulseBar.notifications") else {
            reset()
            return
        }
        if previous != options || previousLimits != store.display.diskOptions.limits {
            previous = options
            previousLimits = store.display.diskOptions.limits
            reset()
        }
        let now = ProcessInfo.processInfo.systemUptime
        var active = Set<String>()
        func check(_ key: String, _ text: String, _ condition: Bool?) {
            active.insert(key)
            guard let event = timers[key, default: RuleTimer()].evaluate(condition, now: now, options: options) else { return }
            let content = UNMutableNotificationContent()
            content.title = event == .alert ? "PulseBar · 资源提醒" : "PulseBar · 已恢复"
            content.body = event == .alert ? text : "下列情况已解除 · " + text
            if options.sound { content.sound = .default }
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: key, content: content, trigger: nil)) { _ in }
        }
        if options.cpu { check("cpu", "CPU 占用达到 \(options.cpuLimit)%", s.cpu.cores.isEmpty ? nil : s.cpu.usage >= Double(options.cpuLimit)) }
        if options.memory {
            let m = s.memory
            check("memory", "内存使用达到 \(options.memoryLimit)%", m.total == 0 ? nil : Double(m.used) / Double(m.total) * 100 >= Double(options.memoryLimit))
        }
        if options.temperature { check("temp", "CPU 均温达到 \(options.temperatureLimit)°C", store.sensors.cpuTemperature.map { $0 >= Double(options.temperatureLimit) }) }
        if options.battery { check("battery", "电池供电且电量不高于 \(options.batteryLimit)%", s.battery.map { !$0.onACPower && $0.percent <= Double(options.batteryLimit) }) }
        if options.offline { check("offline", "主网卡未连接", s.network.interfaceName == "未连接") }
        if options.disk {
            for volume in store.shownVolumes where previousLimits[volume.key] != nil {
                check("disk." + volume.key, store.display.volumeName(volume) + " 剩余空间低于阈值", store.display.lowSpace(volume))
            }
        }
        timers = timers.filter { active.contains($0.key) }
    }
}

struct RuleSettings: View {
    @Binding var options: RuleOptions
    @AppStorage("PulseBar.notifications") private var enabled = false
    @State private var denied = false
    @State private var waiting = false

    private func authorize(_ on: Bool) {
        guard on else { enabled = false; return }
        waiting = true
        Task {
            let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
            waiting = false
            enabled = granted
            denied = !granted
            if denied { openSettings() }
        }
    }
    private func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=com.local.pulsebar") {
            NSWorkspace.shared.open(url)
        }
    }
    private func threshold(_ title: String, _ on: Binding<Bool>, _ value: Binding<Int>, _ unit: String = "%", range: ClosedRange<Int> = 1...100) -> some View {
        HStack {
            Toggle(title, isOn: on)
            Spacer()
            HStack(spacing: 6) {
                Button { value.wrappedValue -= 1 } label: { Image(systemName: "minus") }
                    .disabled(value.wrappedValue <= range.lowerBound).accessibilityLabel("降低" + title)
                Text("\(value.wrappedValue)\(unit)").frame(width: 50).monospacedDigit()
                Button { value.wrappedValue += 1 } label: { Image(systemName: "plus") }
                    .disabled(value.wrappedValue >= range.upperBound).accessibilityLabel("提高" + title)
            }.buttonStyle(.bordered).disabled(!on.wrappedValue)
        }
    }
    var body: some View {
        Section {
            Toggle("允许 PulseBar 发送通知", isOn: Binding(get: { enabled }, set: authorize)).disabled(waiting)
            if denied { Button("打开系统通知设置", action: openSettings) }
        } footer: {
            Text("仅在本机判断。通知权限需手动开启，导入配置不会授予权限。")
        }
        Section("触发条件") {
            threshold("CPU 占用达到", $options.cpu, $options.cpuLimit)
            threshold("内存使用达到", $options.memory, $options.memoryLimit)
            threshold("CPU 平均温度达到", $options.temperature, $options.temperatureLimit, "°C", range: 40...110)
            threshold("电池供电且电量不高于", $options.battery, $options.batteryLimit)
            Toggle("磁盘空间不足 · 在磁盘页为各卷设阈值", isOn: $options.disk)
            Toggle("主网卡断开 · 无需联网探测", isOn: $options.offline)
        }
        Section {
            Picker("持续时间", selection: $options.delay) {
                ForEach([5,10,30,60,300], id: \.self) { Text("\($0) 秒").tag($0) }
            }
            Picker("同一提醒冷却", selection: $options.cooldown) {
                ForEach([1,5,15,30,60], id: \.self) { Text("\($0) 分钟").tag($0) }
            }
            Toggle("恢复时通知", isOn: $options.recovery)
            Toggle("播放提示音", isOn: $options.sound)
        } footer: { Text("同一异常持续期间只提醒一次。恢复后重新触发仍需满足冷却时间。") }
    }
}
