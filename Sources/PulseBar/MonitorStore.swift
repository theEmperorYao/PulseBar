import Foundation
import Combine
import MonitorCore
import Darwin
import FanControlIPC

/// One telemetry publication per sample. Input/navigation remain separate from sampled data,
/// so a core-by-core history update never emits dozens of full inspector invalidations.
@MainActor final class MonitorStore: ObservableObject {
    private struct Telemetry {
        var feed = DeveloperFeed()
        var history = HistoryFrame()
        var energy = [ProcessIdentity: ProcessEnergy]()
        var powerLeaders = StableSlots<ProcessReading>(count: 4)
        var gpuLeaders = StableSlots<ProcessReading>(count: 4)
        var gpu = GPUReading.empty
        var snapshot: SystemSnapshot?
        var cpuLeaders = StableSlots<ProcessReading>(count: 4)
        var memoryLeaders = StableSlots<ProcessReading>(count: 6)
        var processes: [ProcessReading] = []
        var processesByMemory: [ProcessReading] = []
        var sensors = SensorReading.empty
        var temperatureHistory: [Double] = []
        var gpuHistory: [Double] = []
        var cpuHistory: [Double] = []
        var systemHistory: [Double] = []
        var memoryHistory: [Double] = []
        var menuTemperatures: [Double] = []
        var menuDown: [Double] = []
        var downloadHistory: [Double] = []
        var uploadHistory: [Double] = []
        var coreHistories: [Int: [Double]] = [:]
        var selectedCPUHistory: [Double] = []
        var selectedMemoryHistory: [Double] = []
    }
    private var fanObserver: AnyCancellable?
    private let archiveURL: URL?
    init(archiveURL: URL? = nil, developerMode: DeveloperMode = DeveloperMode(), fanClient: FanControlClient? = nil) {
        self.fanControl = fanClient ?? FanControlClient()
        self.archiveURL = archiveURL
        self.developerMode = developerMode
        self.developerTab = developerMode.tabs.first ?? .ports
        fanObserver = fanControl.$profiles.map { !$0.isEmpty }.removeDuplicates().sink { [queue, worker] active in
            queue.async { worker.controllingFans = active }
        }
    }
    @Published var hoveredVolumeID: String?
    @Published var machineExpanded = false
    @Published var overviewOverflows = false
    @Published var networkTab: NetworkTab = .overview
    @Published private(set) var developerMode: DeveloperMode
    var developerEnabled: Bool { developerMode.enabled }
    var developerTabs: [DeveloperTab] { developerMode.tabs }
    @Published var display = DisplayPreferences() {
        didSet {
            if !visibleSections.contains(activeSection) { activeSection = visibleSections.first ?? .cpu }
            if display.options.sampling != oldValue.options.sampling { updatePolicy() }
            if style.historySeconds != oldValue.options.historySeconds {
                historyRange = HistoryRange(rawValue: style.historySeconds) ?? .live
            }
            if style.interface != oldValue.options.interface {
                telemetry.menuDown.removeAll()
            }
            if style.sensor != oldValue.options.sensor { telemetry.menuTemperatures.removeAll() }
            refreshTick = 0
        }
    }
    lazy var networkModel = NetworkPanelModel()
    var settingsVisible = false { didSet { updatePolicy() } }

    func releaseProcessLists() {
        guard panelState == .hidden, !settingsVisible else { return }
        telemetry.processes = []
        telemetry.processesByMemory = []
        telemetry.energy = [:]
    }
    private var refreshTick = 0
    var visibleSections: [MonitorSection] {
        style.order.filter { $0 == .developer ? developerEnabled : display.panel.contains($0) }
    }

    func applyDeveloperMode(_ mode: DeveloperMode) {
        guard mode != developerMode else { return }
        dockerPoll?.cancel()
        dockerPoll = nil
        developerMode = mode
        if !mode.enabled && activeSection == .developer { activeSection = visibleSections.first ?? .cpu }
        if !mode.includes(.history) { replayTarget = nil }
        if let fallback = mode.tabs.first, !mode.tabs.contains(developerTab) { developerTab = fallback }
        if timer != nil { configureDeveloperSampling() }
    }

    private func configureDeveloperSampling() {
        let mode = developerMode
        let url = archiveURL?.deletingLastPathComponent().appendingPathComponent("developer.sqlite")
        queue.async { [worker] in worker.configureDeveloper(mode, url: url) }
        signalObserver = nil
        guard mode.includes(.alerts) else { return }
        signalObserver = NotificationCenter.default.publisher(for: DeveloperSignal.notification)
            .sink { [queue, worker] note in
                guard let key = note.userInfo?["key"] as? String, let message = note.userInfo?["message"] as? String else { return }
                queue.async { worker.recorder?.event(key, message, time: Int(Date().timeIntervalSince1970)) }
            }
    }
    var processEnergy: [ProcessIdentity: ProcessEnergy] { telemetry.energy }
    var powerLeaders: [ProcessReading?] { telemetry.powerLeaders.items }
    var gpuLeaders: [ProcessReading?] { telemetry.gpuLeaders.items }
    var replayTarget: Int?
    @Published var developerTab: DeveloperTab = .ports
    var devFeed: DeveloperFeed {
        var feed = telemetry.feed
        if !developerMode.includes(.alerts) { feed.alerts.removeAll() }
        if !developerMode.includes(.history) { feed.error = nil }
        return feed
    }
    private var dockerPoll: Task<Void, Never>?
    private var lastDockerCheck: TimeInterval = -.infinity
    private func checkDockerIfNeeded() {
        guard developerMode.includes(.docker), developerMode.includes(.alerts),
              UserDefaults.standard.bool(forKey: "PulseBar.docker.watch"),
              !(panelState == .detail && activeSection == .developer && developerTab == .docker) else {
            dockerPoll?.cancel()
            dockerPoll = nil
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastDockerCheck >= 15 else { return }
        lastDockerCheck = now
        let engine = UserDefaults.standard.string(forKey: "PulseBar.docker.engine").flatMap(LocalDocker.init(rawValue:)) ?? .preferred
        dockerPoll = Task {
            if let rows = try? await DockerEngine(engine).list(), !Task.isCancelled { engine.report(rows) }
        }
    }
    private var signalObserver: AnyCancellable?

    func loadDevPoints(kind: Int) async -> [DevPoint] {
        guard developerMode.includes(.history) else { return [] }
        return await withCheckedContinuation { continuation in
            queue.async { [worker] in
                let now = Int(Date().timeIntervalSince1970)
                let start = now - (kind == 5 ? 3600 : 86400)
                let rows = worker.recorder?.archive?.read(DevPoint.self, kind: kind, since: start, through: now) ?? []
                continuation.resume(returning: rows)
            }
        }
    }

    func clearDevHistory() {
        guard developerMode.includes(.history) else { return }
        queue.async { [worker] in worker.recorder?.clear() }
    }

    var history: HistoryFrame { telemetry.history }
    @Published var historyRange = HistoryRange.live { didSet { updateHistory() } }
    private func updateHistory() {
        let range: HistoryRange = panelState == .detail ? historyRange : .live
        queue.async { [weak self, worker] in
            guard let frame = worker.archive?.select(range) else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.panelState == .detail { self.objectWillChange.send() }
                self.telemetry.history = frame
            }
        }
    }
    let fanControl: FanControlClient
    private var telemetry = Telemetry()
    var onSectionChanged: ((MonitorSection) -> Void)?
    @Published var activeSection: MonitorSection = .cpu {
        didSet {
            updatePolicy()
            if activeSection != oldValue { onSectionChanged?(activeSection) }
        }
    }
    @Published var cpuTab: CPUTab = .overview { didSet { updatePolicy() } }
    @Published var selectedCore: Int?
    @Published var selectedProcessID: ProcessIdentity?
    @Published var search = ""
    @Published var onlyMyProcesses = false
    @Published var sortByMemory = false
    @Published var isPinned = false
    @Published var directSensors = false
    @Published var actionMessage: String?
    @Published var actionFailed = false
    var snapshot: SystemSnapshot? { telemetry.snapshot }
    var gpu: GPUReading { telemetry.gpu }
    var sensors: SensorReading { telemetry.sensors }
    var processes: [ProcessReading] { telemetry.processes }
    var gpuHistory: [Double] { telemetry.gpuHistory }
    var temperatureHistory: [Double] { telemetry.temperatureHistory }
    var menuTemperatures: [Double] { style.sensor.isEmpty ? temperatureHistory : telemetry.menuTemperatures }
    var menuDown: [Double] { style.interface.isEmpty ? downloadHistory : telemetry.menuDown }
    var cpuHistory: [Double] { telemetry.cpuHistory }
    var systemHistory: [Double] { telemetry.systemHistory }
    var memoryHistory: [Double] { telemetry.memoryHistory }
    var downloadHistory: [Double] { telemetry.downloadHistory }
    var uploadHistory: [Double] { telemetry.uploadHistory }
    var coreHistories: [Int: [Double]] { telemetry.coreHistories }
    var selectedCPUHistory: [Double] { telemetry.selectedCPUHistory }
    var selectedMemoryHistory: [Double] { telemetry.selectedMemoryHistory }
    var topCPUProcesses: [ProcessReading?] { telemetry.cpuLeaders.items }
    var topMemoryProcesses: [ProcessReading?] { telemetry.memoryLeaders.items }

    private let queue = DispatchQueue(label: "com.local.pulsebar.sampling", qos: .utility)
    private var timer: DispatchSourceTimer?
    private let worker = SamplingWorker()
    private let resourceRules = ResourceRules()
    var panelState = PanelState.hidden {
        didSet {
            updatePolicy()
            guard oldValue != panelState else { return }
            objectWillChange.send()
            // Live history already arrives with each sample. Only a non-live
            // inspector changes the archive selection when it opens or closes.
            if historyRange != .live && (oldValue == .detail || panelState == .detail) {
                updateHistory()
            }
        }
    }

    private func updatePolicy() {
        let policy = SamplingPolicy(panel: panelState, section: activeSection, tab: cpuTab, settingsVisible: settingsVisible, options: display.options.sampling)
        queue.async { [worker] in worker.policy = policy }
    }

    func stop() {
        fanControl.disconnect()
        resourceRules.reset()
        signalObserver = nil
        dockerPoll?.cancel()
        timer?.cancel()
        timer = nil
        queue.sync { worker.archive?.savePending() }
    }

    var onVolumesChanged: (() -> Void)?
    var onSample: (() -> Void)?

    var selectedProcess: ProcessReading? { processes.first { $0.identity == selectedProcessID } }
    var filteredProcesses: [ProcessReading] {
        let source = sortByMemory ? telemetry.processesByMemory : telemetry.processes
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard onlyMyProcesses || !query.isEmpty else { return source }
        let uid = getuid()
        return source.filter { process in
            (!onlyMyProcesses || process.identity.uid == uid) &&
            (query.isEmpty || process.name.localizedCaseInsensitiveContains(query) || String(process.identity.pid).contains(query))
        }
    }

    func resumeAfterSleep() {
        guard timer == nil else { return }
        queue.async { [worker] in worker.resetDeltas() }
        start()
    }

    func start() {
        guard timer == nil else { return }
        updatePolicy()
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: 1, leeway: .milliseconds(100))
        let url = archiveURL
        configureDeveloperSampling()
        source.setEventHandler { [weak self, worker] in
            if worker.archive == nil { worker.archive = MetricHistory(url: url, onDemand: true) }
            let frame = autoreleasepool { worker.sample() }
            Task { @MainActor [weak self] in self?.accept(frame) }
        }
        timer = source
        source.resume()
    }

    private func accept(_ frame: SamplingWorker.Frame) {
        let value = frame.value, gpu = frame.gpu, sensors = frame.sensors
        var next = telemetry
        next.history = frame.history
        next.feed = frame.feed
        next.snapshot = value
        if let batch = frame.processes, panelState != .hidden || settingsVisible {
            next.energy = batch.energy
            next.powerLeaders.update(batch.powerLeaders)
            next.gpuLeaders.update(batch.gpuLeaders)
            next.processes = batch.all
            next.processesByMemory = batch.byMemory
            next.cpuLeaders.refresh(batch.all, options: style.sampling, memory: false)
            next.memoryLeaders.refresh(batch.byMemory, options: style.sampling, memory: true)
        }
        if let date = frame.sensorDate {
            var values = Dictionary(sensors.temperatures.map { ($0.id, $0.value) }, uniquingKeysWith: max)
            values[""] = sensors.cpuTemperature
            let peak = sensors.temperatures.filter { ["CPU", "GPU"].contains($0.category) }.map(\.value).max()
            fanControl.sample(temperatures: values, peak: peak, time: date)
        }
        next.sensors = sensors
        next.gpu = gpu
        if let usage = gpu.utilization { append(usage, to: &next.gpuHistory) }
        if let temperature = sensors.cpuTemperature { append(temperature, to: &next.temperatureHistory) }
        append(value.cpu.usage, to: &next.cpuHistory)
        append(value.cpu.system, to: &next.systemHistory)
        append(Double(value.memory.used), to: &next.memoryHistory)
        append(value.network.downloadBytesPerSecond, to: &next.downloadHistory)
        append(value.network.uploadBytesPerSecond, to: &next.uploadHistory)
        for core in value.cpu.cores {
            var history = next.coreHistories[core.id] ?? []
            append(core.usage, to: &history)
            next.coreHistories[core.id] = history
        }
        if let identity = selectedProcessID, let selected = frame.processes?.all.first(where: { $0.identity == identity }) {
            append(selected.cpuPercent, to: &next.selectedCPUHistory)
            append(Double(selected.residentBytes), to: &next.selectedMemoryHistory)
        }
        if selectedCore == nil { selectedCore = value.cpu.cores.first?.id }
        let refresh = refreshTick == 0
        refreshTick = (refreshTick + 1) % display.seconds
        if refresh && (panelState != .hidden || settingsVisible) { objectWillChange.send() }
        let changed = telemetry.snapshot?.storage.volumes.map(\.id) != value.storage.volumes.map(\.id)
        telemetry = next
        if changed { onVolumesChanged?() }
        if !style.sensor.isEmpty, let c = primaryTemperature { append(c, to: &telemetry.menuTemperatures) }
        if !style.interface.isEmpty, let down = overviewSpeeds.down { append(down, to: &telemetry.menuDown) }
        if let id = hoveredVolumeID, !shownVolumes.contains(where: { $0.id == id }) { hoveredVolumeID = nil }
        resourceRules.update(self)
        checkDockerIfNeeded()
        if refresh { onSample?() }
    }

    func selectProcess(_ process: ProcessReading) {
        if selectedProcessID != process.identity {
            var next = telemetry
            next.selectedCPUHistory = [process.cpuPercent]
            next.selectedMemoryHistory = [Double(process.residentBytes)]
            objectWillChange.send()
            telemetry = next
            actionMessage = nil
            selectedProcessID = process.identity
        }
    }

    func showProcesses() {
        if activeSection != .cpu { activeSection = .cpu }
        if cpuTab != .processes { cpuTab = .processes }
    }

    private func append(_ value: Double, to history: inout [Double]) {
        history.append(value.isFinite ? max(0, value) : 0)
        if history.count > 60 { history.removeFirst(history.count - 60) }
    }
}
