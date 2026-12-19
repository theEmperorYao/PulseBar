// Sensor-key catalog reference: exelban/stats, commit
// d3677f1abfeaf809d52c70f31d337f8161b9eaa1, Modules/Sensors/values.swift.
// Copyright (c) 2019 Serhiy Mytrovtsiy; source headers also credit 2021.
// MIT license: see Resources/ThirdPartyNotices.txt and SensorBridge.c.
import Darwin
import Foundation
import SystemBridge

public struct SensorValue: Identifiable, Codable, Sendable {
    public let id: String
    public let name: String
    public let value: Double
    public let unit: String
    public let category: String
    public init(id: String, name: String, value: Double, unit: String, category: String) {
        self.id = id; self.name = name; self.value = value; self.unit = unit; self.category = category
    }
}

public struct SensorReading: Codable, Sendable {
    /// Arithmetic average of successfully read CPU die temperature sensors; not a fabricated package value.
    public let cpuTemperature: Double?
    public let fans: [SensorValue]
    public var fanRanges: [Int: ClosedRange<Double>]?
    public var electrical: [SensorValue] = []
    public let temperatures: [SensorValue]
    public let source: String
    public let status: String
    public init(cpuTemperature: Double?, fans: [SensorValue], temperatures: [SensorValue], source: String, status: String) {
        self.cpuTemperature = cpuTemperature; self.fans = fans; self.temperatures = temperatures
        self.source = source; self.status = status
    }
    public static let empty = SensorReading(cpuTemperature: nil, fans: [], temperatures: [], source: "AppleSMC", status: "正在读取传感器")
}

// Numeric payloads are decoded without aligned unsafe loads. Zero is valid (especially stopped fans).
enum SMCNumberDecoder {
    static func decode(type: String, bytes: [UInt8]) -> Double? {
        let value: Double?
        switch type {
        case "ui8 ":
            value = bytes.first.map(Double.init)
        case "ui16":
            value = bytes.count >= 2 ? Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) : nil
        case "ui32":
            value = bytes.count >= 4 ? Double(UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])) : nil
        case "si8 ":
            value = bytes.first.map { Double(Int8(bitPattern: $0)) }
        case "si16":
            value = bytes.count >= 2 ? Double(Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))) : nil
        case "si32":
            value = bytes.count >= 4 ? Double(Int32(bitPattern: UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3]))) : nil
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            let bits = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            value = Double(Float(bitPattern: bits))
        default:
            guard bytes.count >= 2, type.count == 4 else { return nil }
            let chars = Array(type)
            guard let integerBits = Int(String(chars[2]), radix: 16),
                  let fractionBits = Int(String(chars[3]), radix: 16) else { return nil }
            let bits = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
            if type.hasPrefix("sp"), integerBits + fractionBits == 15 {
                value = Double(Int16(bitPattern: bits)) / pow(2, Double(fractionBits))
            } else if type.hasPrefix("fp"), integerBits + fractionBits == 16 {
                value = Double(bits) / pow(2, Double(fractionBits))
            } else {
                value = nil
            }
        }
        guard let value, value.isFinite else { return nil }
        return value
    }
}

/// Read-only AppleSMC access. No administrator helper or fan-control writes are used.
/// The undocumented AppleSMC protocol is machine-dependent; failed keys remain unavailable.
/// Call serially on the same background queue as SystemSampler.
public final class SensorSampler {
    private var reader: OpaquePointer?
    private var connectionStatus: Int32 = 0
    private var lastConnectionAttempt: TimeInterval = -.infinity
    private let descriptors: [Descriptor]
    private var activeDescriptors: [Descriptor]?
    private var lastDiscovery: TimeInterval = -.infinity
    private var fanCount: Int = 0

    private struct Descriptor {
        let key: String
        let name: String
        let category: String
    }

    public init() {
        descriptors = Self.descriptors(for: Self.cpuBrand())
        connect()
    }

    deinit { if let reader { pb_smc_destroy(reader) } }

    public func sample() -> SensorReading {
        if reader == nil, ProcessInfo.processInfo.systemUptime - lastConnectionAttempt >= 30 { connect() }
        guard reader != nil else {
            return SensorReading(cpuTemperature: nil, fans: [], temperatures: [], source: "AppleSMC",
                                 status: "无法访问传感器（\(String(format: "0x%08x", connectionStatus))）")
        }
        let now = ProcessInfo.processInfo.systemUptime
        // Reprobe periodically so a transient failed initial payload does not hide a
        // supported sensor forever, and fan topology can recover after wake.
        var discovered: [String: Double] = [:]
        if activeDescriptors == nil || now - lastDiscovery >= 60 {
            lastDiscovery = now
            activeDescriptors = descriptors.filter { descriptor in
                guard let value = readNumber(descriptor.key) else { return false }
                discovered[descriptor.key] = value
                return value > 0 && value < 150
            }
            // Clamp as a Double before converting; malformed float payloads must not trap Int.
            fanCount = Int(min(10, max(0, readNumber("FNum") ?? 0)))
        }
        var temperatures: [SensorValue] = []
        for descriptor in activeDescriptors ?? [] {
            guard let value = discovered[descriptor.key] ?? readNumber(descriptor.key), value > 0, value < 150 else { continue }
            temperatures.append(SensorValue(id: descriptor.key, name: descriptor.name, value: value, unit: "°C", category: descriptor.category))
        }
        var fans: [SensorValue] = []
        var ranges: [Int: ClosedRange<Double>] = [:]
        for index in 0..<fanCount {
            let key = "F\(index)Ac"
            guard let value = readNumber(key), value >= 0, value < 30_000 else { continue }
            if let low = readNumber("F\(index)Mn"), let high = readNumber("F\(index)Mx"),
               low >= 0, high <= 30000, low < high {
                ranges[index] = low...high
            }
            let name = fanCount == 2 ? (index == 0 ? "左风扇" : "右风扇") : "风扇 \(index + 1)"
            fans.append(SensorValue(id: key, name: name, value: value, unit: "rpm", category: "风扇"))
        }
        let cpuValues = temperatures.filter { $0.category == "CPU" }.map(\.value)
        let average = cpuValues.isEmpty ? nil : cpuValues.reduce(0, +) / Double(cpuValues.count)
        let available = !temperatures.isEmpty || !fans.isEmpty
        // Drop the stale connection after sleep/disconnection and retry after five seconds.
        // Never retain stale values as current, or spin on unsupported hardware every second.
        if !available {
            if let reader { pb_smc_destroy(reader) }
            reader = nil; activeDescriptors = nil
            lastConnectionAttempt = now - 25
        }
        var reading = SensorReading(cpuTemperature: average, fans: fans, temperatures: temperatures,
                             source: "AppleSMC", status: available ? "正常" : "暂时没有可用读数")
        reading.fanRanges = ranges
        for (key, label, unit) in [("PSTR","整机功率","W"), ("PDTR","直流输入","W"), ("PDBR","显示供电","W"),
                                   ("PPBR","电池功率","W"), ("VD0R","输入电压","V"), ("ID0R","输入电流","A")] {
            guard let value = readNumber(key), value.isFinite, abs(value) < 1000 else { continue }
            reading.electrical.append(SensorValue(id: key, name: label, value: value, unit: unit, category: "供电"))
        }
        return reading
    }

    private func connect() {
        lastConnectionAttempt = ProcessInfo.processInfo.systemUptime
        reader = pb_smc_create(&connectionStatus)
        activeDescriptors = nil
        lastDiscovery = -.infinity
    }

    private func readNumber(_ key: String) -> Double? {
        guard let reader else { return nil }
        var raw = PBSMCValue()
        guard pb_smc_read(reader, key, &raw) == 0 else { return nil }
        let type = withUnsafePointer(to: &raw.data_type) {
            $0.withMemoryRebound(to: CChar.self, capacity: 5) { String(cString: $0) }
        }
        let bytes = withUnsafeBytes(of: raw.bytes) { Array($0.prefix(min(32, Int(raw.data_size)))) }
        return SMCNumberDecoder.decode(type: type, bytes: bytes)
    }

    private static func cpuBrand() -> String {
        var length = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &length, nil, 0) == 0, length > 0 else { return "" }
        var bytes = [CChar](repeating: 0, count: length)
        guard sysctlbyname("machdep.cpu.brand_string", &bytes, &length, nil, 0) == 0 else { return "" }
        return String(cString: bytes)
    }

    // Small read-only key map. Names for M1 sensors follow the MIT Stats sensor catalog;
    // these temperature IDs are not claimed to map to host_processor_info logical indices.
    private static func descriptors(for brand: String) -> [Descriptor] {
        var list: [Descriptor] = []
        func add(_ keys: [String], category: String, prefix: String) {
            list += keys.enumerated().map { Descriptor(key: $0.element, name: "\(prefix) \($0.offset + 1)", category: category) }
        }
        if brand.contains("Apple M1") {
            add(["Tp01", "Tp05", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0X", "Tp0b"], category: "CPU", prefix: "CPU 性能核温度")
            add(["Tp09", "Tp0T"], category: "CPU", prefix: "CPU 能效核温度")
            add(["Tg05", "Tg0D", "Tg0L", "Tg0T"], category: "GPU", prefix: "GPU 温度")
            add(["Tm02", "Tm06", "Tm08", "Tm09"], category: "内存", prefix: "内存温度")
        } else if brand.contains("Apple M2") {
            add(["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0X", "Tp0b", "Tp0f", "Tp0j"], category: "CPU", prefix: "CPU 性能核温度")
            add(["Tp1h", "Tp1t", "Tp1p", "Tp1l"], category: "CPU", prefix: "CPU 能效核温度")
            add(["Tg0f", "Tg0j"], category: "GPU", prefix: "GPU 温度")
        } else if brand.contains("Apple M3") {
            add(["Tf04", "Tf09", "Tf0A", "Tf0B", "Tf0D", "Tf0E", "Tf44", "Tf49", "Tf4A", "Tf4B", "Tf4D", "Tf4E"], category: "CPU", prefix: "CPU 性能核温度")
            add(["Te05", "Te0L", "Te0P", "Te0S"], category: "CPU", prefix: "CPU 能效核温度")
            add(["Tf14", "Tf18", "Tf19", "Tf1A", "Tf24", "Tf28", "Tf29", "Tf2A"], category: "GPU", prefix: "GPU 温度")
        } else if brand.contains("Apple M") {
            // Avoid unverified model-specific core names on newer chips.
            add(["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0X", "Tp0b", "Tp0f", "Tp0j", "Te05", "Te0S", "Te09", "Te0H"], category: "CPU", prefix: "CPU 温度传感器")
            add(["Tg0G", "Tg0H", "Tg1U", "Tg1k", "Tg0K", "Tg0L", "Tg0d", "Tg0e", "Tg0j", "Tg0k"], category: "GPU", prefix: "GPU 温度传感器")
        } else {
            add(["TC0P", "TC0D", "TC0F", "TC0E"], category: "CPU", prefix: "CPU 温度")
            add(["TG0P", "TG0D"], category: "GPU", prefix: "GPU 温度")
        }
        list += [Descriptor(key: "TB0T", name: "电池温度", category: "电池"),
                 Descriptor(key: "Ts0P", name: "掌托温度", category: "机身")]
        return list
    }
}
