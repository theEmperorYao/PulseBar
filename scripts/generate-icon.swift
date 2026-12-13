#!/usr/bin/env swift
import AppKit
import Foundation

// Deterministic project-owned artwork, rendered with AppKit. No downloaded assets.
guard CommandLine.arguments.count == 2 else {
    fputs("Usage: generate-icon.swift /absolute/path/AppIcon.iconset\n", stderr)
    exit(2)
}
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func renderIcon(size: Int, filename: String) throws {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw NSError(domain: "PulseBar.Icon", code: 1)
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let scale = CGFloat(size) / 1024
    context.cgContext.scaleBy(x: scale, y: scale)
    let plate = NSBezierPath(roundedRect: NSRect(x: 74, y: 74, width: 876, height: 876), xRadius: 196, yRadius: 196)
    NSGradient(starting: NSColor(srgbRed: 0.16, green: 0.20, blue: 0.27, alpha: 1),
               ending: NSColor(srgbRed: 0.075, green: 0.09, blue: 0.13, alpha: 1))!
        .draw(in: plate, angle: -90)
    NSColor.white.withAlphaComponent(0.14).setStroke()
    plate.lineWidth = 3
    plate.stroke()

    let grid = NSBezierPath()
    for y in [CGFloat(330), 512, 694] {
        grid.move(to: NSPoint(x: 188, y: y))
        grid.line(to: NSPoint(x: 836, y: y))
    }
    NSColor.white.withAlphaComponent(0.07).setStroke()
    grid.lineWidth = 3
    grid.stroke()

    let points: [NSPoint] = [
        .init(x: 190, y: 460), .init(x: 310, y: 460), .init(x: 385, y: 585),
        .init(x: 470, y: 300), .init(x: 566, y: 735), .init(x: 652, y: 460),
        .init(x: 835, y: 460)
    ]
    let fill = NSBezierPath()
    fill.move(to: NSPoint(x: 190, y: 264))
    for point in points { fill.line(to: point) }
    fill.line(to: NSPoint(x: 835, y: 264))
    fill.close()
    NSColor(srgbRed: 0.23, green: 0.66, blue: 1, alpha: 0.11).setFill()
    fill.fill()

    let pulse = NSBezierPath()
    pulse.move(to: points[0])
    for point in points.dropFirst() { pulse.line(to: point) }
    pulse.lineWidth = 38
    pulse.lineJoinStyle = .round
    pulse.lineCapStyle = .round
    NSColor(srgbRed: 0.33, green: 0.79, blue: 1, alpha: 1).setStroke()
    pulse.stroke()
    let end = NSBezierPath(ovalIn: NSRect(x: 813, y: 438, width: 44, height: 44))
    NSColor(srgbRed: 0.64, green: 0.91, blue: 1, alpha: 1).setFill()
    end.fill()
    NSGraphicsContext.restoreGraphicsState()
    guard let data = bitmap.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "PulseBar.Icon", code: 2)
    }
    try data.write(to: output.appendingPathComponent(filename))
}

for logical in [16, 32, 128, 256, 512] {
    try renderIcon(size: logical, filename: "icon_\(logical)x\(logical).png")
    try renderIcon(size: logical * 2, filename: "icon_\(logical)x\(logical)@2x.png")
}
