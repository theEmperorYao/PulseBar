import Foundation

public enum FanControlConfiguration {
    public static let appIdentifier = "com.local.pulsebar"
    public static let helperIdentifier = "com.local.pulsebar.fanhelper"
    public static let helperExecutable = "PulseBarFanHelper"
    public static let daemonPlist = "com.local.pulsebar.fanhelper.plist"
    public static let heartbeatSeconds: TimeInterval = 2
    public static let leaseSeconds: TimeInterval = 8
}

/// The full privileged surface. No caller-provided paths, commands or SMC keys.
@objc public protocol FanControlXPC {
    func getStatus(reply: @escaping (Data) -> Void)
    func setAutomatic(fanIndex: Int, reply: @escaping (Data) -> Void)
    func setTargetRPM(fanIndex: Int, rpm: Double, reply: @escaping (Data) -> Void)
    func takeOver(fanIndex: Int, observedRPM: Double, rpm: Double, reply: @escaping (Data) -> Void)
    func heartbeat(reply: @escaping (Data) -> Void)
}

public enum FanOperatingMode: String, Codable, Sendable {
    case automatic, manual, unknown
}

public struct FanControlCapability: Codable, Identifiable, Sendable {
    public let id: Int
    public let name: String
    public let currentRPM: Double
    public let minimumRPM: Double
    public let maximumRPM: Double
    public let mode: FanOperatingMode
    public let targetRPM: Double?
    public let canControl: Bool
    public let takeoverRPM: Double?
    public let unavailableReason: String?
    public init(id: Int, name: String, currentRPM: Double, minimumRPM: Double, maximumRPM: Double,
                mode: FanOperatingMode, targetRPM: Double?, canControl: Bool, unavailableReason: String?, takeoverRPM: Double? = nil) {
        self.takeoverRPM = takeoverRPM
        self.id = id; self.name = name; self.currentRPM = currentRPM
        self.minimumRPM = minimumRPM; self.maximumRPM = maximumRPM
        self.mode = mode; self.targetRPM = targetRPM; self.canControl = canControl
        self.unavailableReason = unavailableReason
    }
}

public struct FanControlStatus: Codable, Sendable {
    public let fans: [FanControlCapability]
    public let helperVersion: String
    public let leaseRemainingSeconds: Double?
    public init(fans: [FanControlCapability], helperVersion: String, leaseRemainingSeconds: Double?) {
        self.fans = fans; self.helperVersion = helperVersion; self.leaseRemainingSeconds = leaseRemainingSeconds
    }
}

public struct FanAppliedTarget: Codable, Sendable, Equatable {
    public let fanIndex: Int
    public let requestedRPM: Double
    public let effectiveRPM: Double
    public let wasClamped: Bool
    public init(fanIndex: Int, requestedRPM: Double, effectiveRPM: Double, wasClamped: Bool) {
        self.fanIndex = fanIndex; self.requestedRPM = requestedRPM
        self.effectiveRPM = effectiveRPM; self.wasClamped = wasClamped
    }
}

public struct FanControlFailure: Error, LocalizedError, Codable, Sendable {
    public let code: String
    public let message: String
    public var errorDescription: String? { message }
    public init(code: String, message: String) { self.code = code; self.message = message }
}

public struct FanControlResponse: Codable, Sendable {
    public let status: FanControlStatus?
    public let appliedTarget: FanAppliedTarget?
    public let error: FanControlFailure?
    public init(status: FanControlStatus? = nil, appliedTarget: FanAppliedTarget? = nil, error: FanControlFailure? = nil) {
        self.status = status; self.appliedTarget = appliedTarget; self.error = error
    }
    public func encoded() -> Data {
        (try? JSONEncoder().encode(self)) ?? Data(#"{"error":{"code":"encoding","message":"无法编码风扇状态"}}"#.utf8)
    }
}

public enum FanAuthorizationState: String, Sendable {
    case notRegistered, requiresApproval, enabled, signatureRequired, unavailable
    public var title: String {
        switch self {
        case .notRegistered: return "尚未启用风扇控制"
        case .requiresApproval: return "等待在系统设置中批准"
        case .enabled: return "风扇控制服务已启用"
        case .signatureRequired: return "需要受信任的签名版本"
        case .unavailable: return "风扇控制服务不可用"
        }
    }
}

/// Pure validation. The helper must re-read limits immediately before every write.
public enum FanTargetPolicy {
    public static func validated(fanIndex: Int, requestedRPM: Double, minimumRPM: Double, maximumRPM: Double) throws -> FanAppliedTarget {
        guard fanIndex >= 0, fanIndex < 10 else {
            throw FanControlFailure(code: "fan_index", message: "风扇编号无效。")
        }
        guard minimumRPM.isFinite, maximumRPM.isFinite, minimumRPM >= 0,
              maximumRPM > 0, maximumRPM >= minimumRPM else {
            throw FanControlFailure(code: "hardware_limits", message: "无法核实风扇硬件转速范围。")
        }
        guard requestedRPM.isFinite, requestedRPM > 0 else {
            throw FanControlFailure(code: "invalid_rpm", message: "手动目标必须是大于零的有限转速。")
        }
        let effective = min(maximumRPM, max(minimumRPM, requestedRPM))
        return FanAppliedTarget(fanIndex: fanIndex, requestedRPM: requestedRPM,
                                effectiveRPM: effective, wasClamped: effective != requestedRPM)
    }
}
