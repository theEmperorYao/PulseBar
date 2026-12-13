import Foundation

/// Hardware limits read from F<n>Mn/F<n>Mx. This metadata is not permission to write SMC.
public struct FanHardwareLimits: Codable, Sendable, Equatable {
    public let minimumRPM: Double
    public let maximumRPM: Double

    public init(minimumRPM: Double, maximumRPM: Double) {
        self.minimumRPM = minimumRPM
        self.maximumRPM = maximumRPM
    }

    public var isValid: Bool {
        minimumRPM.isFinite && maximumRPM.isFinite
            && minimumRPM >= 0 && maximumRPM > 0 && minimumRPM <= maximumRPM
    }

    /// Pure planning result. No hardware access, mode transition, or helper installation occurs.
    /// The caller should show any adjustment to the user; a future helper must validate again.
    public func validateManualTarget(_ requestedRPM: Double) throws -> ValidatedFanTarget {
        guard isValid else { throw FanTargetValidationError.invalidHardwareLimits }
        guard requestedRPM.isFinite, requestedRPM >= 0 else {
            throw FanTargetValidationError.invalidRequestedRPM
        }
        let effective = min(maximumRPM, max(minimumRPM, requestedRPM))
        return ValidatedFanTarget(requestedRPM: requestedRPM, effectiveRPM: effective,
                                  wasClamped: effective != requestedRPM)
    }
}

public struct ValidatedFanTarget: Codable, Sendable, Equatable {
    public let requestedRPM: Double
    public let effectiveRPM: Double
    public let wasClamped: Bool
}

public enum FanTargetValidationError: Error, LocalizedError, Equatable {
    case invalidHardwareLimits
    case invalidRequestedRPM

    public var errorDescription: String? {
        switch self {
        case .invalidHardwareLimits: return "风扇硬件转速范围尚未验证，不能应用手动目标。"
        case .invalidRequestedRPM: return "目标转速必须是有限的非负数。"
        }
    }
}
