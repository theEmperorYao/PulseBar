import Foundation
import IOKit

public struct PeripheralCharge: Codable, Sendable {
    public let name: String
    public let percent: Int
}

/// Values from AppleSmartBattery, keeping unavailable measurements distinct from a real zero.
public struct PowerMetrics: Codable, Sendable {
    public let cycles, designCycles: Int?
    public let remainingMAh, fullMAh, nominalMAh, designMAh: Int?
    public let batteryVolts, batteryAmps: Double?
    public let systemWatts, inputWatts, inputVolts, inputAmps: Double?
    public let adapterWatts: Int?
    public let minutesToFull, minutesToEmpty: Int?
    public let peripherals: [PeripheralCharge]
    public static let empty = PowerMetrics(properties: [:], peripherals: [])

    public var nominalPercent: Double? {
        guard let nominalMAh, let designMAh, designMAh > 0 else { return nil }
        return Double(nominalMAh) / Double(designMAh) * 100
    }

    init(properties p: [String: Any], peripherals: [PeripheralCharge]) {
        self.peripherals = peripherals
        let capacity = p["BatteryData"] as? [String: Any] ?? [:]
        let telemetry = p["PowerTelemetryData"] as? [String: Any] ?? [:]
        let adapter = p["AdapterDetails"] as? [String: Any] ?? [:]
        func number(_ value: Any?, _ range: ClosedRange<Int> = 0...65_534) -> Int? {
            guard let n = value as? Int, range.contains(n) else { return nil }
            return n
        }
        func scaled(_ value: Any?, _ range: ClosedRange<Int>) -> Double? {
            number(value, range).map { Double($0) / 1_000 }
        }
        cycles = number(p["CycleCount"])
        designCycles = number(p["DesignCycleCount9C"], 1...65_534)
        remainingMAh = number(capacity["AppleRawCurrentCapacity"] ?? p["AppleRawCurrentCapacity"])
        fullMAh = number(capacity["AppleRawMaxCapacity"] ?? capacity["FullChargeCapacity"] ?? p["AppleRawMaxCapacity"], 1...65_534)
        nominalMAh = number(capacity["NominalChargeCapacity"] ?? p["NominalChargeCapacity"], 1...65_534)
        designMAh = number(capacity["DesignCapacity"] ?? p["DesignCapacity"], 1...65_534)
        batteryVolts = scaled(p["Voltage"], 1...60_000)
        // The registry can encode a discharging signed 32-bit current as an unsigned number.
        let current = (p["InstantAmperage"] ?? p["Amperage"]) as? NSNumber
        batteryAmps = scaled(current.map { Int($0.int32Value) }, -50_000...50_000)
        systemWatts = scaled(telemetry["SystemLoad"], 0...500_000)
        let plugged = p["ExternalConnected"] as? Bool
        inputWatts = plugged == true ? scaled(telemetry["SystemPowerIn"], 0...500_000) : nil
        inputVolts = plugged == true ? scaled(telemetry["SystemVoltageIn"], 0...60_000) : nil
        inputAmps = plugged == true ? scaled(telemetry["SystemCurrentIn"], 0...50_000) : nil
        adapterWatts = plugged == true ? number(adapter["Watts"], 1...500) : nil
        let charging = p["IsCharging"] as? Bool
        minutesToFull = charging == true ? number(p["AvgTimeToFull"], 1...65_534) : nil
        minutesToEmpty = plugged == false && charging == false ? number(p["AvgTimeToEmpty"], 1...65_534) : nil
    }
}

public struct PowerSampler {
    public init() {}

    public func sample() -> PowerMetrics {
        var properties: [String: Any] = [:]
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if service != 0 {
            defer { IOObjectRelease(service) }
            var dictionary: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(service, &dictionary, kCFAllocatorDefault, 0) == KERN_SUCCESS {
                properties = dictionary?.takeRetainedValue() as? [String: Any] ?? [:]
            }
        }
        return PowerMetrics(properties: properties, peripherals: attachedBatteries())
    }

    private func attachedBatteries() -> [PeripheralCharge] {
        var devices: [UInt64: PeripheralCharge] = [:]
        for type in ["AppleDeviceManagementHIDEventService", "IOHIDDevice"] {
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(type), &iterator) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }
            while true {
                let service = IOIteratorNext(iterator)
                guard service != 0 else { break }
                defer { IOObjectRelease(service) }
                func property(_ key: String) -> Any? {
                    IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                }
                var id: UInt64 = 0
                guard let percent = property("BatteryPercent") as? Int, (0...100).contains(percent),
                      IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS else { continue }
                let name = property("Product") as? String ?? "HID 外设"
                devices[id] = PeripheralCharge(name: name, percent: percent)
            }
        }
        return devices.keys.sorted().compactMap { devices[$0] }
    }
}
