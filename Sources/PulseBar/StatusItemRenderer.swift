import AppKit

/// Match the reference utility's compact arrangement: vertical captions, a CPU histogram,
/// two capacity meters, and separately aligned upload/download readings.
@MainActor enum StatusItemRenderer {
    enum Layout: String { case combined, cpu }

    static func image(cores: [Double], usage: Double?, memoryFraction: Double? = nil,
                      diskAvailable: UInt64? = nil, diskUsedFraction: Double? = nil,
                      downloadBytesPerSecond: Double = 0, uploadBytesPerSecond: Double = 0,
                      layout: Layout = .combined, appearance: NSAppearance? = nil,
                      selected: Bool = false, thermalWarning: Bool = false, heavyPower: Bool = false) -> NSImage {
        let dark = selected || appearance?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let ink = dark ? NSColor.white : NSColor.black.withAlphaComponent(0.86)
        let blue = thermalWarning ? NSColor.systemOrange : heavyPower ? NSColor.systemTeal : NSColor(srgbRed: dark ? 0.23 : 0.08, green: dark ? 0.63 : 0.48, blue: dark ? 1 : 0.94, alpha: 1)
        let background = backing(layout: layout, dark: dark, ink: ink)
        let up = rate(uploadBytesPerSecond), down = rate(downloadBytesPerSecond)
        let image = raster(size: background.size) {
            background.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
            bars(cores, in: NSRect(x: 10, y: 3, width: 54, height: 16), color: blue)
            if layout == .combined {
                meter(NSRect(x: 79, y: 2, width: 8, height: 18), fraction: memoryFraction, color: blue)
                meter(NSRect(x: 101, y: 2, width: 8, height: 18), fraction: diskUsedFraction, color: blue)
                text(up, rect: NSRect(x: 124, y: 10.5, width: 49, height: 11), size: 9, weight: .medium, ink: ink, rightAligned: true)
                text(down, rect: NSRect(x: 124, y: 0.5, width: 49, height: 11), size: 9, weight: .medium, ink: ink, rightAligned: true)
            }
        }
        image.isTemplate = false
        let cpu = usage.map { String(format: "CPU %.0f%%", bounded($0, maximum: 100)) } ?? "CPU 正在读取"
        let memory = memoryFraction.map { String(format: "内存 %.0f%%", bounded($0 * 100, maximum: 100)) } ?? "内存正在读取"
        image.accessibilityDescription = layout == .combined
            ? "\(cpu)，\(memory)，SSD 容量，上传 \(up)，下载 \(down)"
            : cpu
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
        let key = layout.rawValue + (dark ? "-dark" : "-light")
        if let cached = backings[key] { return cached }
        let image = raster(size: NSSize(width: layout == .combined ? 173 : 67, height: 22)) {
            verticalCaption("CPU", x: 0, ink: ink)
            let graph = NSRect(x: 9, y: 2, width: 56, height: 18)
            track(graph, ink: ink)
            if layout == .combined {
                verticalCaption("MEM", x: 70, ink: ink)
                track(NSRect(x: 79, y: 2, width: 8, height: 18), ink: ink)
                verticalCaption("SSD", x: 92, ink: ink)
                track(NSRect(x: 101, y: 2, width: 8, height: 18), ink: ink)
                text("↗", rect: NSRect(x: 114, y: 10.5, width: 8, height: 11), size: 9, weight: .medium, ink: ink)
                text("↙", rect: NSRect(x: 114, y: 0.5, width: 8, height: 11), size: 9, weight: .medium, ink: ink)
            }
        }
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
        style.lineBreakMode = .byClipping
        (value as NSString).draw(in: rect, withAttributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight),
            .foregroundColor: ink,
            .paragraphStyle: style
        ])
    }

    private static func track(_ rect: NSRect, ink: NSColor) {
        let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), xRadius: 1.6, yRadius: 1.6)
        ink.withAlphaComponent(0.06).setFill()
        border.fill()
        ink.withAlphaComponent(0.24).setStroke()
        border.lineWidth = 0.5
        border.stroke()
    }

    private static func meter(_ rect: NSRect, fraction: Double?, color: NSColor) {
        guard let fraction else { return }
        var fill = rect.insetBy(dx: 1, dy: 1)
        fill.size.height *= CGFloat(bounded(fraction, maximum: 1))
        guard fill.height > 0 else { return }
        color.withAlphaComponent(0.86).setFill()
        NSBezierPath(roundedRect: fill, xRadius: 1, yRadius: 1).fill()
    }

    private static func bars(_ values: [Double], in rect: NSRect, color: NSColor) {
        guard !values.isEmpty else { return }
        let count = min(16, values.count)
        let gap: CGFloat = 0.5
        let width = (rect.width - CGFloat(count - 1) * gap) / CGFloat(count)
        color.setFill()
        for index in 0..<count {
            let slice = values[index * values.count / count..<(index + 1) * values.count / count]
            let value = slice.reduce(0) { $0 + bounded($1, maximum: 100) } / Double(slice.count)
            let start = CGFloat(index) * (width + gap)
            let left = (start * 2).rounded() / 2
            let right = ((start + width) * 2).rounded() / 2
            let bar = NSRect(x: rect.minX + left, y: rect.minY, width: right - left,
                             height: max(0.5, CGFloat(value / 100) * rect.height))
            let radius = min(0.8, bar.height / 2)
            NSBezierPath(roundedRect: bar, xRadius: radius, yRadius: radius).fill()
        }
    }
}
