import AppKit
import Foundation
import MonitorCore

/// Resolves icons only for rows being rendered. Application and helper executables share a
/// bounded cache, so a one-second metrics refresh does not repeatedly query Launch Services.
@MainActor
final class ProcessIconResolver {
    static let shared = ProcessIconResolver()

    private final class Entry {
        let image: NSImage?
        let expiresAt: TimeInterval

        init(image: NSImage?, lifetime: TimeInterval) {
            self.image = image
            self.expiresAt = ProcessInfo.processInfo.systemUptime + lifetime
        }
    }

    private let cache = NSCache<NSString, Entry>()
    func clear() { cache.removeAllObjects() }
    private let positiveLifetime: TimeInterval = 300
    private let negativeLifetime: TimeInterval = 15

    private init() {
        cache.countLimit = 160
        cache.totalCostLimit = 8 * 1024 * 1024
    }

    func image(for process: ProcessReading) -> NSImage? {
        // A path is stable across refreshes and shared by multiple instances of an executable.
        // Without one, include start time so a recycled PID never inherits another app's icon.
        let executableKey = !process.executablePath.isEmpty ? "file:" + process.executablePath
            : "pid:\(process.identity.pid):\(process.identity.startTime)"
        if let entry = cached(executableKey) { return entry.image }

        let executableURL = process.executablePath.isEmpty ? nil : URL(fileURLWithPath: process.executablePath).standardizedFileURL
        let enclosingApp = executableURL.flatMap(outermostApplication)
        if let app = enclosingApp, let entry = cached("app:" + app.path), let icon = entry.image {
            remember(icon, key: executableKey)
            return icon
        }

        let running = NSRunningApplication(processIdentifier: process.identity.pid)
        // Sampling and rendering are separate moments. If the PID was reused, don't attach the
        // new process's icon to an old row; the original executable remains a valid fallback.
        let matchesExecutable = executableURL == nil ||
            running?.executableURL?.standardizedFileURL.path == executableURL?.path
        let runningApp = matchesExecutable ? running : nil
        let appURL = enclosingApp ?? runningApp?.bundleURL.flatMap(outermostApplication)
        let appKey = appURL.map { "app:" + $0.path }
        if let appKey, let entry = cached(appKey), let icon = entry.image {
            remember(icon, key: executableKey)
            return icon
        }

        var icon: NSImage?
        let isNestedHelper = appURL != nil && runningApp?.bundleURL?.standardizedFileURL.path != appURL?.path
        if !isNestedHelper {
            icon = runningApp?.icon
        }
        // Chrome/Electron helpers can be nested .app bundles with generic helper artwork.
        // Resolve their outer application rather than displaying the helper executable icon.
        if icon == nil, let appURL, FileManager.default.fileExists(atPath: appURL.path) {
            icon = NSWorkspace.shared.icon(forFile: appURL.path)
        }
        if icon == nil {
            icon = runningApp?.icon
        }
        if icon == nil, let executableURL, FileManager.default.fileExists(atPath: executableURL.path) {
            icon = NSWorkspace.shared.icon(forFile: executableURL.path)
        }

        let resolved = icon?.copy() as? NSImage
        if let resolved { resolved.isTemplate = false }
        remember(resolved, key: executableKey)
        if let appKey, resolved != nil { remember(resolved, key: appKey) }
        return resolved
    }

    /// The first `.app` component is the user-facing app, even for deeply nested helpers.
    private func outermostApplication(_ url: URL) -> URL? {
        var candidate = URL(fileURLWithPath: "/", isDirectory: true)
        for component in url.standardizedFileURL.pathComponents.dropFirst() {
            candidate.appendPathComponent(component, isDirectory: true)
            if component.lowercased().hasSuffix(".app") { return candidate }
        }
        return nil
    }

    private func cached(_ key: String) -> Entry? {
        guard let entry = cache.object(forKey: key as NSString) else { return nil }
        guard entry.expiresAt > ProcessInfo.processInfo.systemUptime else {
            cache.removeObject(forKey: key as NSString)
            return nil
        }
        return entry
    }

    private func remember(_ image: NSImage?, key: String) {
        let entry = Entry(image: image, lifetime: image == nil ? negativeLifetime : positiveLifetime)
        // Account for a small rendered icon; NSCache may evict earlier under memory pressure.
        cache.setObject(entry, forKey: key as NSString, cost: image == nil ? 64 : 64 * 64 * 4)
    }
}
