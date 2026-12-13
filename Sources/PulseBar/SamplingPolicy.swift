import MonitorCore
import Foundation

enum PanelState { case hidden, overview, detail }

struct SamplingPolicy {
    var panel: PanelState = .hidden
    var section: MonitorSection = .cpu
    var tab: CPUTab = .overview

    struct Plan {
        let memory, hardware, processes, clients, sensors, interfaces: Bool
    }

    func plan(tick: Int) -> Plan {
        let detail = panel == .detail
        let cpu = detail && section == .cpu
        let clients = cpu && [.energy, .gpu, .processes].contains(tab)
        return Plan(memory: tick % 2 == 0 || (detail && section == .memory),
                    hardware: tick % 3 == 0 || cpu,
                    processes: tick % 5 == 0 || clients || (cpu && tab == .overview) || (detail && section == .memory),
                    clients: clients, sensors: tick % 3 == 0,
                    interfaces: tick % 5 == 0 || (detail && section == .network))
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

    private var tick = 0
    private let sampler = SystemSampler()
    private var processSampler = ProcessSampler()
    private let sensorSampler = SensorSampler()
    private let gpuSampler = GPUSampler()
    private var sensors = SensorReading.empty
    private var gpu = GPUReading.empty

    struct Processes {
        let all, byMemory, powerLeaders, gpuLeaders: [ProcessReading]
        let energy: [ProcessIdentity: ProcessEnergy]
    }

    struct Frame {
        let value: SystemSnapshot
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
        let plan = policy.plan(tick: tick)
        tick += 1
        let value = sampler.sample(memory: plan.memory, hardware: plan.hardware,
                                   clients: plan.clients, interfaces: plan.interfaces,
                                   networkVisible: policy.panel == .detail && policy.section == .network,
                                   diskVisible: policy.panel == .detail && policy.section == .disk)
        if plan.sensors { sensors = sensorSampler.sample() }
        if plan.hardware { gpu = gpuSampler.sample() }
        let history = archive?.sample(value, sensors: sensors, gpu: gpu) ?? HistoryFrame()
        let batch = plan.processes ? collectProcesses(includeEnergy: plan.clients) : nil
        if let batch {
            recorder?.observe(batch.all, value: value, time: Int(value.timestamp.timeIntervalSince1970))
        }
        return Frame(value: value, sensors: sensors, gpu: gpu, history: history,
                     processes: batch, feed: recorder?.feed ?? DeveloperFeed())
    }

    private func collectProcesses(includeEnergy: Bool) -> Processes {
        let all = processSampler.sample(detailed: includeEnergy, reusePaths: true)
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
