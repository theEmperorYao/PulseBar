import Foundation
import ProcessBridge

/// Serial use only. The app owns one instance on its background sampling queue.
public final class ProcessSampler {
    private struct PreviousCounter {
        let energy: UInt64?
        let cpuTime: UInt64
        let sampledAt: UInt64
    }
    private var previous: [ProcessIdentity: PreviousCounter] = [:]
    private let coreCount: Int

    public init() {
        self.coreCount = max(1, ProcessInfo.processInfo.activeProcessorCount)
    }

    private struct Executable {
        let identity: ProcessIdentity
        let name, path: String
    }
    private var executables: [Int32: Executable] = [:]
    private var refresh: TimeInterval = -.infinity

    public func sample(detailed: Bool = true, reusePaths: Bool = false, currentUserOnly: Bool = false, includeSelfUsage: Bool = false) -> [ProcessReading] {
        let now = ProcessInfo.processInfo.systemUptime
        if !reusePaths || now - refresh >= 15 {
            executables.removeAll(keepingCapacity: true)
            refresh = now
        }
        var current: [Int32: Executable] = [:]
        var count = 0
        guard let pids = pb_copy_process_ids(&count, currentUserOnly ? 1 : 0) else { return [] }
        defer { pb_free_process_ids(pids) }
        var next: [ProcessIdentity: PreviousCounter] = [:]
        next.reserveCapacity(count)
        var readings: [ProcessReading] = []
        readings.reserveCapacity(count)
        var ancestors = [Int32](repeating: 0, count: 128)
        let ancestorCount = pb_copy_ancestor_ids(&ancestors, 128)
        for index in 0..<count {
            let pid = pids[index]
            guard pid > 0 else { continue }
            var info = PBProcessInfo()
            let cached = executables[pid]
            guard pb_sample_process(pid, &info, cached?.identity.startTime ?? 0, cached?.identity.uid ?? 0,
                                    cached?.name, cached?.path, detailed || (includeSelfUsage && pid == getpid()) ? 1 : 0) != 0 else { continue }
            let identity = ProcessIdentity(pid: info.pid, startTime: info.start_time_us, uid: info.uid)
            let sampledAt = DispatchTime.now().uptimeNanoseconds
            let hasCounters = info.has_task_info != 0
            let percent: Double
            if hasCounters, let old = previous[identity] {
                percent = Self.cpuPercentage(current: info.cpu_time_ns, previous: old.cpuTime,
                                             now: sampledAt, then: old.sampledAt, coreCount: coreCount)
            } else {
                percent = 0
            }
            let energy = info.has_energy == 1 ? info.energy_nj : nil
            let old = previous[identity]
            if hasCounters { next[identity] = PreviousCounter(energy: energy, cpuTime: info.cpu_time_ns, sampledAt: sampledAt) }
            let name = String(cString: pb_process_name(&info))
            let path = String(cString: pb_process_path(&info))
            if reusePaths { current[pid] = Executable(identity: identity, name: name, path: path) }
            let restriction = ancestors.withUnsafeBufferPointer {
                pb_process_sample_restriction(&info, $0.baseAddress, ancestorCount)
            }
            var reading = ProcessReading(identity: identity,
                                           name: name.isEmpty ? "PID \(pid)" : name,
                                           executablePath: path,
                                           cpuPercent: percent,
                                           residentBytes: info.resident_bytes,
                                           canTerminate: restriction == 0,
                                           restrictionReason: ProcessController.restrictionMessage(restriction),
                                           hasResourceAccess: hasCounters,
                                           threads: hasCounters ? info.threads : nil,
                                           runningThreads: hasCounters ? info.running_threads : nil,
                                           parentPID: info.parent_pid,
                                           footprint: info.has_rusage != 0 ? info.footprint : nil,
                                           diskRead: info.has_rusage != 0 ? info.disk_read : nil,
                                           diskWritten: info.has_rusage != 0 ? info.disk_written : nil)
            if let old, let last = old.energy, let energy, energy >= last, sampledAt > old.sampledAt {
                let watts = Double(energy - last) / Double(sampledAt - old.sampledAt)
                if watts < 1000 { reading.cpuWatts = watts }
            }
            readings.append(reading)
        }
        executables = current
        previous = next
        readings.sort {
            if $0.cpuPercent != $1.cpuPercent { return $0.cpuPercent > $1.cpuPercent }
            if $0.residentBytes != $1.residentBytes { return $0.residentBytes > $1.residentBytes }
            return $0.identity.pid < $1.identity.pid
        }
        return readings
    }

    static func cpuPercentage(current: UInt64, previous: UInt64, now: UInt64,
                              then: UInt64, coreCount: Int) -> Double {
        guard current >= previous, now > then, coreCount > 0 else { return 0 }
        let value = Double(current - previous) / Double(now - then) / Double(coreCount) * 100
        return min(100, max(0, value.isFinite ? value : 0))
    }
}
