import Foundation

public struct FanProfile: Codable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable {
        case fixed = "手动", quiet = "静音", balanced = "均衡", boost = "强劲", custom = "自定义"
    }
    public var kind: Kind = .balanced
    public var sensor = ""
    public var percent = 50
    public var fixedRPM: Int?
    public var degrees = [45, 65, 85]
    public var speeds = [10, 50, 100]
    public init() {}

    public var points: [(Int, Int)] {
        switch kind {
        case .fixed: return []
        case .quiet: return [(45, 0), (70, 35), (85, 100)]
        case .balanced: return [(40, 10), (65, 50), (82, 100)]
        case .boost: return [(35, 40), (55, 75), (75, 100)]
        case .custom: return Array(zip(degrees, speeds))
        }
    }
    public var valid: Bool {
        if kind == .fixed { return (0...100).contains(percent) }
        let p = points
        return p.count == 3 && p.allSatisfy { (20...95).contains($0.0) && (0...100).contains($0.1) }
            && zip(p, p.dropFirst()).allSatisfy { $0.0 < $1.0 && $0.1 <= $1.1 }
    }
    public func fraction(temperature: Double?) -> Double? {
        guard valid else { return nil }
        if kind == .fixed { return Double(percent) / 100 }
        guard let t = temperature, t.isFinite, (1...125).contains(t) else { return nil }
        let p = points
        for (a, b) in zip(p, p.dropFirst()) where t <= Double(b.0) {
            let progress = max(0, (t - Double(a.0)) / Double(b.0 - a.0))
            return (Double(a.1) + progress * Double(b.1 - a.1)) / 100
        }
        return Double(p[2].1) / 100
    }
    public func target(_ fan: FanControlCapability, temperature: Double?) -> Double? {
        guard fan.canControl, fan.maximumRPM > fan.minimumRPM else { return nil }
        if kind == .fixed, let fixedRPM {
            let rpm = Double(fixedRPM)
            return rpm > 0 && rpm >= fan.minimumRPM && rpm <= fan.maximumRPM ? rpm : nil
        }
        guard let f = fraction(temperature: temperature) else { return nil }
        return (fan.minimumRPM + f * (fan.maximumRPM - fan.minimumRPM)).rounded()
    }
}

struct FanSafety {
    static func allows(cpu: Double?, peak: Double?, serious: Bool, age: TimeInterval) -> Bool {
        guard let cpu, let peak else { return false }
        return !serious && (0...5).contains(age) && (1..<95).contains(cpu) && (1..<95).contains(peak)
    }
}
