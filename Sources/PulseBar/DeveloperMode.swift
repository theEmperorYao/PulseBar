import Foundation

/// Ports and services use the same local listener scan and share a privacy switch.
enum DeveloperModule: String, CaseIterable, Sendable {
    case listeners, docker, jvm, history, alerts, dashboard, pods

    var title: String {
        switch self {
        case .listeners: return "端口与服务"
        case .docker: return "Docker"
        case .jvm: return "JVM"
        case .history: return "进程回溯"
        case .alerts: return "异常检测"
        case .dashboard: return "看板"
        case .pods: return "Kubernetes"
        }
    }

    var tabs: [DeveloperTab] {
        switch self {
        case .listeners: return [.ports, .services]
        case .docker: return [.docker]
        case .jvm: return [.jvm]
        case .history: return [.history]
        case .alerts: return [.alerts]
        case .dashboard: return [.dashboard]
        case .pods: return [.pods]
        }
    }
}

struct DeveloperMode: Equatable, Sendable {
    private static let masterKey = "PulseBar.dev.enabled"
    private static let disabledKey = "PulseBar.dev.disabledModules"

    var enabled: Bool
    private(set) var disabled = Set<DeveloperModule>()

    init(enabled: Bool = true) { self.enabled = enabled }

    init(defaults: UserDefaults, previouslyLaunched: Bool) {
        if defaults.object(forKey: Self.masterKey) == nil {
            // Save the first-run decision before hasLaunched changes on the next launch.
            defaults.set(previouslyLaunched, forKey: Self.masterKey)
        }
        enabled = defaults.bool(forKey: Self.masterKey)
        disabled = Set((defaults.stringArray(forKey: Self.disabledKey) ?? []).compactMap(DeveloperModule.init(rawValue:)))
        if disabled.count == DeveloperModule.allCases.count { disabled.remove(.dashboard) }
    }

    func save(to defaults: UserDefaults) {
        defaults.set(enabled, forKey: Self.masterKey)
        defaults.set(disabled.map(\.rawValue).sorted(), forKey: Self.disabledKey)
    }

    func includes(_ module: DeveloperModule) -> Bool { enabled && !disabled.contains(module) }
    var tabs: [DeveloperTab] { DeveloperModule.allCases.filter(includes).flatMap(\.tabs) }

    func canToggle(_ module: DeveloperModule) -> Bool {
        enabled && (disabled.contains(module) || disabled.count + 1 < DeveloperModule.allCases.count)
    }

    mutating func toggle(_ module: DeveloperModule) {
        guard canToggle(module) else { return }
        if !disabled.insert(module).inserted { disabled.remove(module) }
    }
}
