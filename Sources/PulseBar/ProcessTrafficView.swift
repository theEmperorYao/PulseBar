import AppKit
import MonitorCore
import SwiftUI

struct ProcessTraffic {
    struct Bytes {
        let received: UInt64
        let sent: UInt64
    }
    struct Row: Identifiable {
        let process: ProcessReading
        var id: ProcessIdentity { process.id }
        let download: Double
        let upload: Double
    }

    private var previous: [ProcessIdentity: Bytes] = [:]
    private var timestamp: TimeInterval?

    // The process label can itself contain periods and commas. Parse from the right.
    static func parse(_ csv: String) -> [Int32: Bytes]? {
        var lines = csv.split(whereSeparator: \.isNewline).makeIterator()
        guard let header = lines.next(), header.split(separator: ",") == ["bytes_in", "bytes_out"] else { return nil }
        var counts: [Int32: Bytes] = [:]
        while let line = lines.next() {
            var fields = line.split(separator: ",", omittingEmptySubsequences: false)
            if fields.last == "" { fields.removeLast() }
            guard let outgoing = fields.popLast(), let sent = UInt64(outgoing),
                  let incoming = fields.popLast(), let received = UInt64(incoming),
                  let suffix = fields.last, let dot = suffix.lastIndex(of: "."),
                  let pid = Int32(suffix[suffix.index(after: dot)...]), pid > 0 else { continue }
            counts[pid] = Bytes(received: received, sent: sent)
        }
        return counts
    }

    mutating func consume(_ counts: [Int32: Bytes], processes: [ProcessReading], at now: TimeInterval, limit: Int = 6, minimum: Int = 0) -> [Row] {
        let duration = now - (timestamp ?? now)
        var next: [ProcessIdentity: Bytes] = [:]
        var rows: [Row] = []
        for process in processes {
            guard let value = counts[process.id.pid], process.id.startTime > 0 else { continue }
            next[process.id] = value
            guard duration > 0, duration.isFinite, let last = previous[process.id],
                  value.received >= last.received, value.sent >= last.sent else { continue }
            let down = Double(value.received - last.received) / duration
            let up = Double(value.sent - last.sent) / duration
            if down + up > 0, down + up >= Double(minimum) * 1000, (down + up).isFinite {
                rows.append(Row(process: process, download: down, upload: up))
            }
        }
        previous = next
        timestamp = now
        return Array(rows.sorted { $0.download + $0.upload > $1.download + $1.upload }.prefix(limit))
    }

    // One bounded snapshot, no DNS lookup, sockets or persistent subprocess.
    nonisolated static func sample() async throws -> [Int32: Bytes]? {
        try Task.checkCancellation()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        task.arguments = ["-P", "-L", "1", "-n", "-x", "-J", "bytes_in,bytes_out"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        let reader = pipe.fileHandleForReading
        let fd = reader.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { return nil }
        try task.run()
        defer {
            if task.isRunning { task.terminate() }
            try? reader.close()
        }
        let deadline = ContinuousClock.now + .seconds(2)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var finished = false
        while ContinuousClock.now < deadline && data.count < 1_048_576 {
            try Task.checkCancellation()
            if !finished {
                let size = read(fd, &buffer, buffer.count)
                if size > 0 { data.append(contentsOf: buffer.prefix(size)); continue }
                if size < 0 && errno != EAGAIN && errno != EINTR { return nil }
                finished = size == 0
            }
            if finished && !task.isRunning {
                guard task.terminationStatus == 0 else { return nil }
                return parse(String(decoding: data, as: UTF8.self))
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        return nil
    }
}

// PanelCoordinator orders windows out without removing their hosting views.
// SwiftUI onDisappear alone cannot tell us that the inspector is hidden.
struct TrafficWindow: NSViewRepresentable {
    final class Probe: NSView {
        var report: (Bool) -> Void = { _ in }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                    name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            refresh()
        }
        @objc private func refresh() {
            DispatchQueue.main.async { [weak self] in
                self?.report(self?.window?.occlusionState.contains(.visible) == true)
            }
        }
    }
    @Binding var visible: Bool
    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.report = { visible = $0 }
        return probe
    }
    func updateNSView(_ nsView: Probe, context: Context) {}
}

struct ProcessTrafficView: View {
    @ObservedObject var store: MonitorStore
    @State private var visible = false
    @State private var slots = StableSlots<ProcessTraffic.Row>(count: 6)
    @State private var message = "正在采样…"
    @State private var hovering = false

    var body: some View {
        let count = store.display.options.sampling.trafficCount
        TrafficTable(slots: count == slots.items.count ? slots : .init(count: count), message: message)
        .onHover { hovering = $0 }
        .background(TrafficWindow(visible: $visible))
        .task(id: visible) {
            guard visible else { return }
            var delta = ProcessTraffic()
            slots.update([])
            message = "正在采样…"
            do {
                // Skip brief passes while scrolling through overview modules.
                try await Task.sleep(for: .milliseconds(350))
                var initialized = false
                while !Task.isCancelled {
                    let counts = try? await ProcessTraffic.sample()
                    try Task.checkCancellation()
                    guard let counts, !counts.isEmpty else {
                        slots.update([])
                        message = "当前无法读取进程流量"
                        initialized = false
                        delta = ProcessTraffic()
                        try await Task.sleep(for: .seconds(5))
                        continue
                    }
                    let options = store.display.options.sampling
                    if slots.items.count != options.trafficCount { slots = .init(count: options.trafficCount) }
                    let freeze = hovering && options.freezeOnHover && slots.items.contains { $0 != nil }
                    let rows = delta.consume(counts, processes: store.processes, at: ProcessInfo.processInfo.systemUptime,
                                             limit: freeze ? counts.count : options.trafficCount, minimum: options.trafficMinimum)
                    if freeze {
                        slots.refreshExisting(rows)
                    } else {
                        slots.update(rows)
                    }
                    message = initialized ? "本次采样无活跃进程" : "正在采样…"
                    initialized = true
                    let timing = options.effective(onBattery: store.snapshot?.battery?.onACPower == false)
                    try await Task.sleep(for: .seconds(timing.traffic))
                }
            } catch { /* SwiftUI cancelled sampling on navigation or panel dismissal. */ }
        }
    }
}

struct TrafficTable: View {
    let slots: StableSlots<ProcessTraffic.Row>
    let message: String

    var body: some View {
        VStack(spacing: 7) {
            DetailLabel(text: "进程流量", trailing: "按收发总量选取前 \(slots.items.count) 项")
            VStack(spacing: 4) {
                ForEach(slots.items.indices, id: \.self) { index in
                    Group {
                        if let row = slots.items[index] {
                            HStack(spacing: 5) {
                                ProcessGlyph(process: row.process)
                                Text(row.process.name).truncationMode(.middle)
                                Spacer(minLength: 0)
                                Text("↓ " + Format.rate(row.download)).foregroundStyle(Palette.network).frame(width: 92, alignment: .trailing)
                                Text("↑ " + Format.rate(row.upload)).foregroundStyle(Palette.cpu).frame(width: 92, alignment: .trailing)
                            }.font(.system(size: 11)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8).help("PID \(row.id.pid)")
                        } else {
                            Color.clear.accessibilityHidden(true)
                        }
                    }.frame(maxWidth: .infinity).frame(height: 18)
                }
            }
            .overlay {
                if slots.items.allSatisfy({ $0 == nil }) {
                    Text(message).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Text("系统可归属的 TCP / UDP 流量，含本机通信，合计可能与物理接口不同。")
                .font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}
