import AppKit

/// Match the reference utility's compact arrangement: vertical captions, a CPU histogram,
/// two capacity meters, and separately aligned upload/download readings.
@MainActor enum StatusItemRenderer {
    struct Layout: Equatable {
        let items: Set<MonitorSection>
        static let combined = Layout(items: DisplayPreferences.combined)
        static let cpu = Layout(items: [.cpu])
        var slots: [(item: MonitorSection, x: CGFloat, width: CGFloat)] {
            var x: CGFloat = 0
            return DisplayPreferences.items.filter(items.contains).map { item in
                let width: CGFloat
                switch item {
                case .cpu: width = self == .cpu ? 67 : 70
                case .network: width = 59
                case .system, .battery: width = 42
                default: width = 22
                }
                defer { x += width }
                return (item, x, width)
            }
        }
    }

    static func image(cores: [Double], usage: Double?, memoryFraction: Double? = nil,
                      diskAvailable: UInt64? = nil, diskUsedFraction: Double? = nil,
                      downloadBytesPerSecond: Double = 0, uploadBytesPerSecond: Double = 0,
                      temperature: Double? = nil, battery: Double? = nil, tint: GraphTint = .blue,
                      layout: Layout = .combined, appearance: NSAppearance? = nil,
                      selected: Bool = false, thermalWarning: Bool = false, heavyPower: Bool = false) -> NSImage {
        let dark = selected || appearance?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let ink = dark ? NSColor.white : NSColor.black.withAlphaComponent(0.86)
        let blue = thermalWarning ? NSColor.systemOrange : heavyPower ? NSColor.systemTeal : tint != .blue ? tint.ink : NSColor(srgbRed: dark ? 0.23 : 0.08, green: dark ? 0.63 : 0.48, blue: dark ? 1 : 0.94, alpha: 1)
        let background = backing(layout: layout, dark: dark, ink: ink)
        let up = rate(uploadBytesPerSecond), down = rate(downloadBytesPerSecond)
        let image = raster(size: background.size) {
            background.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
            for (item, x, _) in layout.slots {
                switch item {
                case .cpu: bars(cores, in: NSRect(x: x+10, y: 3, width: 54, height: 16), color: blue)
                case .memory, .disk:
                    meter(NSRect(x: x+9, y: 2, width: 8, height: 18), fraction: item == .memory ? memoryFraction : diskUsedFraction, color: blue)
                case .network:
                    text(up, rect: NSRect(x: x+10, y: 10.5, width: 49, height: 11), size: 9, weight: .medium, ink: ink, rightAligned: true)
                    text(down, rect: NSRect(x: x+10, y: 0.5, width: 49, height: 11), size: 9, weight: .medium, ink: ink, rightAligned: true)
                case .system, .battery:
                    let value = item == .system ? temperature.map { String(format: "%.0f°", $0) } : battery.map { String(format: "%.0f%%", $0) }
                    text(value ?? "—", rect: NSRect(x: x+8, y: 4, width: 33, height: 14), size: 11, weight: .medium, ink: ink)
                case .developer: break
                }
            }
        }
        image.isTemplate = false
        image.accessibilityDescription = layout.slots.map { slot -> String in
            switch slot.item {
            case .cpu: return "CPU " + (usage.map { Format.percent($0) } ?? "—")
            case .memory: return "内存 " + (memoryFraction.map { Format.percent($0 * 100) } ?? "—")
            case .disk: return "磁盘可用 " + (diskAvailable.map(Format.capacity) ?? "—")
            case .network: return "上传 \(up)，下载 \(down)"
            case .system: return "CPU 温度 " + (temperature.map { String(format: "%.0f°C", $0) } ?? "—")
            case .battery: return "电池 " + (battery.map { Format.percent($0) } ?? "—")
            case .developer: return ""
            }
        }.joined(separator: "，")
        return image
    }

    // AppKit may ask for the same status item several times per update (replicants,
    // highlight and multiple displays). Render its 2x backing only once per frame.
    private static func raster(size: NSSize, draw: @escaping () -> Void) -> NSImage {
        guard let context = CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return NSImage(size: size, flipped: false) { _ in draw(); return true }
        }
        context.scaleBy(x: 2, y: 2)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        guard let pixels = context.makeImage() else {
            return NSImage(size: size, flipped: false) { _ in draw(); return true }
        }
        return NSImage(cgImage: pixels, size: size)
    }

    private static var backings: [String: NSImage] = [:]

    private static func backing(layout: Layout, dark: Bool, ink: NSColor) -> NSImage {
        let slots = layout.slots
        let key = slots.map { $0.item.rawValue }.joined() + (dark ? "-dark" : "-light")
        if let cached = backings[key] { return cached }
        let width = slots.reduce(CGFloat.zero) { $0 + $1.width }
        let image = raster(size: NSSize(width: width, height: 22)) {
            for (item, x, _) in slots {
                switch item {
                case .cpu:
                    verticalCaption("CPU", x: x, ink: ink)
                    track(NSRect(x: x+9, y: 2, width: 56, height: 18), ink: ink)
                case .memory, .disk:
                    verticalCaption(item == .memory ? "MEM" : "DSK", x: x, ink: ink)
                    track(NSRect(x: x+9, y: 2, width: 8, height: 18), ink: ink)
                case .network:
                    text("↗", rect: NSRect(x: x, y: 10.5, width: 8, height: 11), size: 9, weight: .medium, ink: ink)
                    text("↙", rect: NSRect(x: x, y: 0.5, width: 8, height: 11), size: 9, weight: .medium, ink: ink)
                case .system, .battery: verticalCaption(item == .system ? "TMP" : "BAT", x: x, ink: ink)
                case .developer: break
                }
            }
        }
        if backings.count >= 4 { backings.removeAll() }
        backings[key] = image
        return image
    }

    private static func bounded(_ value: Double, maximum: Double) -> Double {
        value.isFinite ? min(maximum, max(0, value)) : 0
    }

    static func rate(_ value: Double) -> String {
        let value = value.isFinite ? max(0, value) : 0
        if value >= 999_500_000 { return String(format: "%.1f GB/s", value / 1_000_000_000) }
        if value >= 999_500 { return String(format: value >= 99_950_000 ? "%.0f MB/s" : "%.1f MB/s", value / 1_000_000) }
        if value >= 999.5 { return String(format: "%.0f KB/s", value / 1_000) }
        return String(format: "%.0f B/s", value)
    }

    private static func verticalCaption(_ title: String, x: CGFloat, ink: NSColor) {
        for (index, letter) in title.enumerated() {
            text(String(letter), rect: NSRect(x: x, y: 14 - CGFloat(index) * 6, width: 7, height: 8), size: 6.8, weight: .semibold, ink: ink)
        }
    }

    private static func text(_ value: String, rect: NSRect, size: CGFloat, weight: NSFont.Weight,
                             ink: NSColor, rightAligned: Bool = false) {
        let style = NSMutableParagraphStyle()
        style.alignment = rightAligned ? .right : .center
        style.lineBreakMode = .byTruncatingTail
        (value as NSString).draw(in: rect, withAttributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight),
            .foregroundColor: ink,
            .paragraphStyle: style
        ])
    }

    private static func track(_ rect: NSRect, ink: NSColor) {
        let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), xRadius: 3, yRadius: 3)
        ink.withAlphaComponent(0.095).setFill()
        border.fill()
        ink.withAlphaComponent(0.105).setStroke()
        border.lineWidth = 0.5
        border.stroke()
    }

    private static func meter(_ rect: NSRect, fraction: Double?, color: NSColor) {
        guard let fraction else { return }
        var fill = rect.insetBy(dx: 1, dy: 1)
        fill.size.height *= CGFloat(bounded(fraction, maximum: 1))
        guard fill.height > 0 else { return }
        color.withAlphaComponent(0.90).setFill()
        NSBezierPath(roundedRect: fill, xRadius: 2.4, yRadius: 2.4).fill()
    }

    private static func bars(_ values: [Double], in rect: NSRect, color: NSColor) {
        guard !values.isEmpty else { return }
        let count = min(16, values.count)
        let gap: CGFloat = count > 12 ? 0.5 : 1
        let width = (rect.width - CGFloat(count - 1) * gap) / CGFloat(count)
        let path = NSBezierPath()
        for index in 0..<count {
            let slice = values[index * values.count / count..<(index + 1) * values.count / count]
            let value = slice.reduce(0) { $0 + bounded($1, maximum: 100) } / Double(slice.count)
            let start = CGFloat(index) * (width + gap)
            let left = (start * 2).rounded() / 2
            let right = ((start + width) * 2).rounded() / 2
            let bar = NSRect(x: rect.minX + left, y: rect.minY, width: right - left,
                             height: max(0.5, CGFloat(value / 100) * rect.height))
            let radius = min(1.6, bar.height / 2)
            path.append(NSBezierPath(roundedRect: bar, xRadius: radius, yRadius: radius))
        }
        let top = color.blended(withFraction: 0.32, of: .white) ?? color
        if let gradient = NSGradient(starting: color.withAlphaComponent(0.82), ending: top) {
            gradient.draw(in: path, angle: 90)
        } else {
            color.setFill()
            path.fill()
        }
    }
}

extension StatusItemRenderer {
    private static var widgetBackings: [Bool: (widgets: [MenuWidget], spacing: Int, image: NSImage)] = [:]

    // Report the actual drawn positions, including conditional and repeated widgets.
    static func sensorRanges(_ widgets: [MenuWidget], spacing: Int) -> [Range<CGFloat>] {
        var x: CGFloat = 0
        return widgets.compactMap { widget in
            let end = x + CGFloat(widget.preferredWidth)
            defer { x = end + CGFloat(spacing) }
            return widget.metric.section == .system ? x..<end : nil
        }
    }

    static func render(store: MonitorStore, appearance: NSAppearance, selected: Bool, heavyPower: Bool = false,
                       sensors: (([Range<CGFloat>]) -> Void)? = nil) -> NSImage {
        let dark = selected || appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let ink = dark ? NSColor.white : NSColor.black.withAlphaComponent(0.86)
        let options = store.style.menuBar
        let thermal = ProcessInfo.processInfo.thermalState
        let warning = thermal == .serious || thermal == .critical
        // Preserve the cached, static background for the common configuration.
        if options.widgets.isEmpty, options.spacing == 0, !store.style.fahrenheit,
           let s = store.snapshot, !store.display.menu.contains(.disk) || store.selectedVolume.map(store.display.lowSpace) != true {
            let disk = store.displayedDisk
            let speeds = store.overviewSpeeds
            if !store.display.menu.contains(.network) || (speeds.up != nil && speeds.down != nil) {
                sensors?(Layout(items: store.display.menu).slots.compactMap {
                    $0.item == .system ? $0.x..<($0.x + $0.width) : nil
                })
                return image(cores: s.cpu.cores.map(\.usage), usage: s.cpu.usage,
                             memoryFraction: s.memory.total > 0 ? Double(s.memory.used) / Double(s.memory.total) : nil,
                             diskAvailable: disk.total > 0 ? disk.available : nil,
                             diskUsedFraction: disk.total > 0 ? 1 - Double(disk.available) / Double(disk.total) : nil,
                             downloadBytesPerSecond: speeds.down ?? 0, uploadBytesPerSecond: speeds.up ?? 0,
                             temperature: store.primaryTemperature, battery: s.battery?.percent, tint: store.display.tint,
                             layout: Layout(items: store.display.menu), appearance: appearance, selected: selected,
                             thermalWarning: warning, heavyPower: heavyPower)
            }
        }
        let items = options.active(store.display.menu).map { MenuReading($0, store: store) }.filter {
            $0.widget.visible(value: $0.value, ac: store.snapshot?.battery?.onACPower)
        }
        sensors?(sensorRanges(items.map(\.widget), spacing: options.spacing))
        if items.isEmpty {
            let fallback = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "PulseBar") ?? NSImage(size: NSSize(width: 22, height: 22))
            return fallback
        }
        let width = items.reduce(0) { $0 + $1.widget.preferredWidth } + (items.count - 1) * options.spacing
        let widgets = items.map(\.widget)
        let size = NSSize(width: width, height: 22)
        let backing: NSImage
        if let cached = widgetBackings[dark], cached.widgets == widgets, cached.spacing == options.spacing {
            backing = cached.image
        } else {
            backing = raster(size: size) {
                var origin: CGFloat = 0
                for widget in widgets {
                    let width = CGFloat(widget.preferredWidth)
                    defer { origin += width + CGFloat(options.spacing) }
                    if widget.label {
                        if widget.style == .rates {
                            for (i, arrow) in (widget.reverse ? ["↙", "↗"] : ["↗", "↙"]).enumerated() {
                                text(arrow, rect: NSRect(x: origin, y: i == 0 ? 10.5 : 0.5, width: 8, height: 11),
                                     size: 9, weight: .medium, ink: ink)
                            }
                        } else { verticalCaption(widget.metric.caption, x: origin, ink: ink) }
                    }
                    if widget.border && [.cores, .curve, .meter].contains(widget.style) {
                        let inset: CGFloat = widget.label ? 10 : 0
                        track(NSRect(x: origin + inset, y: 2, width: width - inset - 4, height: 18), ink: ink)
                    }
                }
            }
            widgetBackings[dark] = (widgets, options.spacing, backing)
        }
        let image = raster(size: size) {
            backing.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
            var origin: CGFloat = 0
            for item in items {
                let widget = item.widget
                let tint = widget.color ?? store.display.tint
                let accent = tint == .blue ? NSColor(srgbRed: dark ? 0.23 : 0.08, green: dark ? 0.63 : 0.48, blue: dark ? 1 : 0.94, alpha: 1) : tint.ink
                let hot = item.warn || (widget.metric == .cpu && warning)
                let highlight = hot ? NSColor.systemOrange : widget.metric == .cpu && heavyPower ? NSColor.systemTeal : accent
                let fg = widget.color == nil && !hot ? ink : highlight
                let width = CGFloat(widget.preferredWidth)
                defer { origin += width + CGFloat(options.spacing) }
                let x = origin + (widget.label ? 10 : 0)
                let w = width - (x - origin)
                let trackRect = NSRect(x: x, y: 2, width: w - 4, height: 18)
                switch widget.style {
                case .cores, .curve, .meter:
                    guard let value = item.value else {
                        text("–", rect: trackRect, size: 11, weight: .medium, ink: ink)
                        continue
                    }
                    let rect = trackRect.insetBy(dx: 1, dy: 1)
                    if widget.style == .meter { meter(trackRect, fraction: value / 100, color: highlight) }
                    if widget.style == .cores { bars(item.points, in: rect, color: highlight) }
                    if widget.style == .curve {
                        let points = item.points.suffix(60)
                        let line = NSBezierPath()
                        line.lineWidth = 1.3
                        line.lineJoinStyle = .round
                        for (i, v) in points.enumerated() {
                            let pt = NSPoint(x: rect.maxX - CGFloat(points.count - 1 - i) * rect.width / 59,
                                             y: rect.minY + rect.height * bounded(v / item.ceiling, maximum: 1))
                            if i == 0 { line.move(to: pt) } else { line.line(to: pt) }
                        }
                        highlight.setStroke()
                        line.stroke()
                    }
                case .rates:
                    let rates = widget.reverse ? [item.down, item.up] : [item.up, item.down]
                    for (index, rate) in rates.enumerated() {
                        let y: CGFloat = index == 0 ? 10.5 : 0.5
                        text(rate, rect: NSRect(x: x, y: y, width: w, height: 11), size: 9, weight: .medium, ink: fg, rightAligned: true)
                    }
                default:
                    let size = CGFloat(widget.fontSize)
                    let h = ceil(size * 1.25)
                    text(item.display, rect: NSRect(x: x, y: (22-h)/2, width: w, height: h), size: size, weight: .medium, ink: fg)
                }
            }
        }
        image.accessibilityDescription = items.map(\.description).joined(separator: "，")
        return image
    }
}
