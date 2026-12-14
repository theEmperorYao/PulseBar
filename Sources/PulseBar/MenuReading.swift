import AppKit
import MonitorCore

struct MenuReading {
    let widget: MenuWidget
    var value: Double?
    var title: String
    var display = "—"
    var free = "—"
    var up = "—"
    var down = "—"
    var points = [Double]()
    var ceiling = 100.0
    var warn = false
    var tokens = [String: String]()

    @MainActor init(_ widget: MenuWidget, store: MonitorStore) {
        self.widget = widget
        title = widget.metric.rawValue
        let s = store.snapshot
        func number(_ v: Double, _ suffix: String = "") -> String {
            String(format: "%.*f", widget.decimals, v) + suffix
        }
        func rate(_ v: Double) -> String {
            if !widget.bits && widget.decimals == 0 { return StatusItemRenderer.rate(v) }
            let speed = widget.bits ? v * 8 : v
            let unit = widget.bits ? "b/s" : "B/s"
            for (factor, prefix) in [(1e9,"G"),(1e6,"M"),(1e3,"K")] where speed >= factor {
                return number(speed / factor, " " + prefix + unit)
            }
            return number(speed, " " + unit)
        }
        func percent(_ v: Double?) -> String { v.map { number($0,"%") } ?? "—" }
        switch widget.metric {
        case .cpu:
            value = s?.cpu.usage
            points = widget.style == .cores ? s?.cpu.cores.map(\.usage) ?? [] : store.cpuHistory
        case .gpu:
            value = store.gpu.utilization
            points = store.gpuHistory
        case .memory:
            if let m = s?.memory, m.total > 0 {
                value = Double(m.used) / Double(m.total) * 100
                free = Format.bytes(m.total - min(m.total, m.used))
                if widget.style == .curve { points = store.memoryHistory; ceiling = Double(m.total) }
            }
        case .disk:
            let volume = widget.device.isEmpty ? store.selectedVolume : store.volumes.first { $0.key == widget.device }
            if let volume {
                title = store.display.volumeName(volume)
                value = volume.fraction * 100
                free = store.display.diskOptions.capacity(volume.available)
                warn = store.display.lowSpace(volume)
            } else if !widget.device.isEmpty { title = "离线卷" }
        case .network:
            let speeds = store.overviewSpeeds
            up = speeds.up.map(rate) ?? "—"
            down = speeds.down.map(rate) ?? "—"
            value = speeds.down.map { $0 / 1e6 }
            display = down
            title = "下载"
            points = store.menuDown
            ceiling = max(1, points.max() ?? 1)
        case .temperature:
            value = store.primaryTemperature
            title = "主温度"
            display = value.map { store.style.fahrenheit ? number($0 * 1.8 + 32, "°F") : number($0, "°") } ?? "—"
            points = store.menuTemperatures
        case .fan:
            title = "最高风扇转速"
            value = store.sensors.fans.map(\.value).max()
            if let fan = store.sensors.fans.first(where: { $0.id == widget.device }) {
                value = fan.value
                title = fan.name
            } else if !widget.device.isEmpty { value = nil; title = "风扇" }
            display = value.map { number($0," rpm") } ?? "—"
        case .battery:
            value = s?.battery?.percent
        case .power:
            title = "芯片功耗"
            value = s?.chip.watts["Chip"]
            display = value.map { number($0," W") } ?? "—"
        }
        if widget.metric.unit == "%" { display = percent(value) }
        if widget.style == .free { display = free }
        if widget.style == .custom {
            let volume = (widget.metric == .disk && !widget.device.isEmpty) ? store.volumes.first { $0.key == widget.device } : store.selectedVolume
            tokens = [
                "value": display, "name": title, "cpu.usage": percent(s?.cpu.usage),
                "cpu.temperature": store.sensors.cpuTemperature.map { number($0,"°C") } ?? "—",
                "gpu.usage": percent(store.gpu.utilization),
                "memory.used": s.map { Format.bytes($0.memory.used) } ?? "—",
                "disk.alias": volume.map(store.display.volumeName) ?? "—",
                "disk.free": volume.map { store.display.diskOptions.capacity($0.available) } ?? "—",
                "network.upload": store.overviewSpeeds.up.map(rate) ?? "—",
                "network.download": store.overviewSpeeds.down.map(rate) ?? "—",
                "battery": percent(s?.battery?.percent),
                "power": s?.chip.watts["Chip"].map { number($0," W") } ?? "—"
            ]
            display = widget.expanded(tokens) ?? "—"
        }
    }

    var description: String {
        if widget.style == .rates { return "上传 " + up + "，下载 " + down }
        if widget.metric == .disk && widget.style != .custom { return title + "可用 " + free }
        return title + " " + display
    }
}
