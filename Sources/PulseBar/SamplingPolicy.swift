import MonitorCore
import Foundation

enum PanelState { case hidden, overview, detail }

struct SamplingPolicy {
    var panel: PanelState = .hidden
    var section: MonitorSection = .cpu
    var tab: CPUTab = .overview

    var settingsVisible = false
    var options = SamplingOptions()

    struct Plan {
        let memory, hardware, processes, clients, sensors, interfaces: Bool
    }

    func plan(tick: Int, onBattery: Bool = false) -> Plan {
        let interval = options.isValid ? options.effective(onBattery: onBattery) : .init()
        let detail = panel == .detail
        let cpu = detail && section == .cpu
        let needsClients = cpu && [.energy, .gpu, .processes].contains(tab)
        let boost = options.boost && !(options.saveOnBattery && onBattery)
        let processPanel = needsClients || (cpu && tab == .overview) || (detail && section == .memory)
        let processes = tick % interval.processes == 0 || (boost && processPanel)
        let clients = needsClients && processes
        return Plan(memory: tick % interval.memory == 0 || (boost && detail && section == .memory),
                    hardware: tick % interval.hardware == 0 || (boost && cpu) || clients,
                    processes: processes, clients: clients, sensors: tick % interval.sensors == 0,
                    interfaces: tick % interval.interfaces == 0 || (boost && detail && section == .network))
    }
}

/// Mutable state is confined to MonitorStore's serial sampling queue.
final class SamplingWorker: @unchecked Sendable {
    var policy = SamplingPolicy()
    var archive: MetricHistory?
    private(set) var recorder: DeveloperRecorder?

    func configureDeveloper(_ mode: DeveloperMode, url: URL?) {
        guard mode.includes(.alerts) || mode.includes(.history) else {
            recorder = nil
            return
        }
        if recorder == nil { recorder = DeveloperRecorder(url: url) }
        recorder?.configure(mode)
        recorder?.prepare(now: Int(Date().timeIntervalSince1970))
    }

    private var onBattery = false
    private var presenting = false
    private var tick = 0
    private let sampler = SystemSampler()
    private var processSampler = ProcessSampler()
    private let sensorSampler = SensorSampler()
    private let gpuSampler = GPUSampler()
    var controllingFans = false
    private var sensors = SensorReading.empty
    private var gpu = GPUReading.empty

    struct Processes {
        let all, byMemory, powerLeaders, gpuLeaders: [ProcessReading]
        let energy: [ProcessIdentity: ProcessEnergy]
    }

    struct Frame {
        let value: SystemSnapshot
        let sensorDate: Date?
        let sensors: SensorReading
        let gpu: GPUReading
        let history: HistoryFrame
        let processes: Processes?
        let feed: DeveloperFeed
    }

    func resetDeltas() {
        tick = 0
        sampler.resetDeltas()
        processSampler = ProcessSampler()
    }

    func sample() -> Frame {
        let plan = policy.plan(tick: tick, onBattery: onBattery)
        tick += 1
        let value = sampler.sample(memory: plan.memory, hardware: plan.hardware,
                                   clients: plan.clients, interfaces: plan.interfaces,
                                   networkVisible: policy.panel == .detail && policy.section == .network,
                                   diskVisible: policy.panel == .detail && policy.section == .disk)
        onBattery = value.battery?.onACPower == false
        let sensorDate = plan.sensors || controllingFans ? Date() : nil
        if sensorDate != nil { sensors = sensorSampler.sample() }
        if plan.hardware { gpu = gpuSampler.sample() }
        let history = archive?.sample(value, sensors: sensors, gpu: gpu) ?? HistoryFrame()
        let visible = policy.panel != .hidden || policy.settingsVisible
        let due = plan.processes || (visible && !presenting)
        presenting = visible
        let batch = visible && due ? collectProcesses(includeEnergy: plan.clients) : nil
        if due, let recorder {
            let time = Int(value.timestamp.timeIntervalSince1970)
            if recorder.needsProcesses {
                let rows = batch?.all ?? processSampler.sample(detailed: false, reusePaths: true, currentUserOnly: true)
                recorder.observe(rows, value: value, time: time)
            } else {
                recorder.prepare(now: time)
            }
        }
        return Frame(value: value, sensorDate: sensorDate, sensors: sensors, gpu: gpu, history: history,
                     processes: batch, feed: recorder?.feed ?? DeveloperFeed())
    }

    private func collectProcesses(includeEnergy: Bool) -> Processes {
        let all = processSampler.sample(detailed: includeEnergy, reusePaths: true, includeSelfUsage: policy.settingsVisible)
        let byMemory = all.sorted {
            $0.residentBytes == $1.residentBytes ? $0.identity.pid < $1.identity.pid : $0.residentBytes > $1.residentBytes
        }
        guard includeEnergy else {
            return Processes(all: all, byMemory: byMemory, powerLeaders: [], gpuLeaders: [], energy: [:])
        }
        let clients = sampler.gpuClients
        let energy = Dictionary(all.map { p in
            let gpu = clients[p.identity]
            return (p.identity, ProcessEnergy(gpuPercent: gpu?.gpuPercent,
                watts: p.cpuWatts.map { $0 + (gpu?.watts ?? 0) }))
        }, uniquingKeysWith: { _, latest in latest })
        func leaders(_ key: KeyPath<ProcessEnergy, Double?>) -> [ProcessReading] {
            func value(_ p: ProcessReading) -> Double { energy[p.identity]?[keyPath: key] ?? 0 }
            return Array(all.filter { value($0) > 0 }.sorted { value($0) > value($1) }.prefix(4))
        }
        return Processes(all: all, byMemory: byMemory, powerLeaders: leaders(\.watts),
                         gpuLeaders: leaders(\.gpuPercent), energy: energy)
    }
}
