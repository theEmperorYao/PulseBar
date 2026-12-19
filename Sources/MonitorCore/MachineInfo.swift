import Foundation
import IOKit

public struct MachineInfo: Sendable {
    public let model, identifier, chip, system, build: String

    public var shortModel: String {
        model.components(separatedBy: " (").first ?? model
    }

    public func processorDetail(cpu: Int?, gpu: Int?) -> (title: String, help: String) {
        guard let cpu, cpu > 0, let gpu, gpu > 0 else { return (chip, chip) }
        return ("\(chip)（\(cpu)+\(gpu)）", "CPU \(cpu) 核 · GPU \(gpu) 核")
    }

    static func deviceProperty(_ key: String, path: String = "IODeviceTree:/product") -> String? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, path)
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        guard let data = IORegistryEntryCreateCFProperty(entry, key as CFString, nil, 0)?
            .takeRetainedValue() as? Data else { return nil }
        return String(data: data.prefix { $0 != 0 }, encoding: .utf8)
    }

    static func firstAvailable(_ values: String?...) -> String {
        for value in values {
            if let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return text }
        }
        return "不可用"
    }

    public static func read() -> Self {
        let process = ProcessInfo.processInfo
        let version = process.operatingSystemVersion
        let id = firstAvailable(SystemSampler.sysctlString("hw.model"), deviceProperty("model", path: "IODeviceTree:/"))
        return Self(
            model: firstAvailable(deviceProperty("product-name"), id), identifier: id,
            chip: firstAvailable(SystemSampler.sysctlString("machdep.cpu.brand_string"), deviceProperty("product-soc-name")),
            system: "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
            build: firstAvailable(SystemSampler.sysctlString("kern.osversion")))
    }
}
