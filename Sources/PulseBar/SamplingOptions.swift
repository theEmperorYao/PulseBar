import SwiftUI

struct SamplingOptions: Codable, Equatable, Sendable {
    struct Intervals: Codable, Equatable, Sendable {
        var memory = 2, hardware = 3, sensors = 3, interfaces = 5, processes = 5, traffic = 2
        static let economy = Intervals(memory: 5, hardware: 10, sensors: 10, interfaces: 10, processes: 15, traffic: 5)
        static let fast = Intervals(memory: 1, hardware: 1, sensors: 1, interfaces: 1, processes: 1, traffic: 1)
        static let choices = [1, 2, 3, 5, 10, 15, 30]
        var isValid: Bool {
            [memory, hardware, sensors, interfaces, processes, traffic].allSatisfy(Self.choices.contains)
        }
    }
    enum Ranking: String, Codable, CaseIterable, Sendable {
        case live = "实时", stable = "稳定", manual = "手动"
    }
    var intervals = Intervals()
    var boost = true
    var saveOnBattery = false
    var rankMode = Ranking.stable
    var rankSeconds = 5
    var freezeOnHover = true
    var freezeSelection = true
    var readableOnly = false
    var grouped = false
    var showPID = true
    var cpuCount = 4, memoryCount = 6, trafficCount = 6
    var trafficMinimum = 0
    static let counts = [3, 4, 5, 6, 8, 10]
    static let minimums = [0, 1, 10, 100, 1000]
    var isValid: Bool {
        intervals.isValid && [2, 5, 10, 15, 30].contains(rankSeconds)
            && [cpuCount, memoryCount, trafficCount].allSatisfy(Self.counts.contains)
            && Self.minimums.contains(trafficMinimum)
    }

    func shouldRank(last: TimeInterval, now: TimeInterval, frozen: Bool) -> Bool {
        guard !frozen else { return false }
        switch rankMode {
        case .live: return true
        case .stable: return now - last >= Double(rankSeconds)
        case .manual: return false
        }
    }

    func effective(onBattery: Bool) -> Intervals {
        guard saveOnBattery && onBattery else { return intervals }
        let eco = Intervals.economy
        return Intervals(memory: max(intervals.memory, eco.memory),
                         hardware: max(intervals.hardware, eco.hardware),
                         sensors: max(intervals.sensors, eco.sensors),
                         interfaces: max(intervals.interfaces, eco.interfaces),
                         processes: max(intervals.processes, eco.processes),
                         traffic: max(intervals.traffic, eco.traffic))
    }
}

struct SamplingOptionsView: View {
    @ObservedObject var store: MonitorStore
    let change: (DisplayPreferences) -> Void
    private var options: SamplingOptions { store.display.options.sampling }

    private func field<Value>(_ key: WritableKeyPath<SamplingOptions, Value>) -> Binding<Value> {
        Binding(get: { options[keyPath: key] }, set: { value in
            var display = store.display
            display.options.sampling[keyPath: key] = value
            change(display)
        })
    }

    private func interval(_ title: String, _ path: WritableKeyPath<SamplingOptions.Intervals, Int>) -> some View {
        Picker(title, selection: field((\SamplingOptions.intervals).appending(path: path))) {
            ForEach(SamplingOptions.Intervals.choices, id: \.self) { Text("每 \($0) 秒").tag($0) }
        }
    }

    private func count(_ title: String, _ path: WritableKeyPath<SamplingOptions, Int>) -> some View {
        Picker(title, selection: field(path)) {
            ForEach(SamplingOptions.counts, id: \.self) { Text("\($0) 行").tag($0) }
        }
    }

    var body: some View {
        Section {
            HStack {
                Text("应用采样预设")
                Spacer()
                Button("节能") { field(\.intervals).wrappedValue = .economy }
                Button("均衡") { field(\.intervals).wrappedValue = .init() }
                Button("实时") { field(\.intervals).wrappedValue = .fast }
            }
            Toggle("查看详情时加快对应指标采集", isOn: field(\.boost))
            Toggle("使用电池时自动节能", isOn: field(\.saveOnBattery))
            if options.saveOnBattery && store.snapshot?.battery?.onACPower == false {
                Label("正在使用电池，已限制采样速度", systemImage: "leaf.fill").foregroundStyle(.green)
            }
        } header: { Text("性能模式") } footer: {
            Text("电池自动节能会暂停详情提速。CPU、主接口网速及磁盘读写仍每秒采样。")
        }
        Section("采样间隔") {
            interval("内存", \.memory)
            interval("GPU 与芯片功耗", \.hardware)
            interval("温度与风扇", \.sensors)
            interval("网卡明细", \.interfaces)
            interval("系统进程", \.processes)
            interval("进程流量 · 仅在流量页", \.traffic)
        }
        Section {
            Picker("进程管理列表排序", selection: field(\.rankMode)) {
                ForEach(SamplingOptions.Ranking.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            if options.rankMode == .stable {
                Picker("排名更新间隔", selection: field(\.rankSeconds)) {
                    ForEach([2,5,10,15,30], id: \.self) { Text("每 \($0) 秒").tag($0) }
                }
            }
            Toggle("悬停时固定排名", isOn: field(\.freezeOnHover))
            Toggle("选中进程时固定排名", isOn: field(\.freezeSelection))
            Toggle("隐藏无法读取资源的进程", isOn: field(\.readableOnly))
            Toggle("默认按应用合并", isOn: field(\.grouped))
            Toggle("显示 PID 列", isOn: field(\.showPID))
        } header: { Text("进程管理") } footer: {
            Text("固定排名时仍更新数值并移除已退出的进程。点进程列表旁的刷新按钮可立即重新排序。")
        }
        Section("固定摘要行数") {
            count("CPU 进程", \.cpuCount)
            count("内存进程", \.memoryCount)
            count("网络进程", \.trafficCount)
            Picker("最低进程流量", selection: field(\.trafficMinimum)) {
                ForEach(SamplingOptions.minimums, id: \.self) { Text($0 == 0 ? "不限" : "\($0) KB/s").tag($0) }
            }
        }
    }
}
