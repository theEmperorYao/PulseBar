import Foundation
import Darwin
import DiskArbitration
import IOKit

public struct StorageMetrics: Codable, Sendable {
    public let drives: [StorageDrive]
    public let volumes: [MountedVolume]
    public static let empty = StorageMetrics(drives: [], volumes: [])
}

public struct MountedVolume: Codable, Sendable, Identifiable {
    public let id: String
    public let uuid: String?
    public let internalDevice: Bool?
    public let device: String?
    public let physicalID: UInt64?
    // Never persist a user-provided mount path as a metric key.
    public var historyKey: String? {
        if id == "/" { return "disk" }
        guard local, let uuid, let parsed = UUID(uuidString: uuid) else { return nil }
        return "volume." + parsed.uuidString
    }
    public var key: String { id == "/" ? "/" : uuid ?? id }
    public var name: String { id == "/" ? "启动盘" : String(id.dropFirst("/Volumes/".count)) }
    public let fileSystem: String
    public let local: Bool
    public let total, available: UInt64
}

public struct StorageDrive: Codable, Sendable, Identifiable {
    public let id: UInt64
    public let device, name: String
    public let counters: StorageCounters
    public let rates: StorageRates?
    public let health: StorageHealth?
}

public struct StorageRates: Codable, Sendable {
    public let readBytes, writtenBytes, reads, writes: Double // per second
}

public struct StorageCounters: Codable, Sendable {
    public let readBytes, writtenBytes, reads, writes: UInt64

    func rates(since old: Self?, elapsed: TimeInterval) -> StorageRates? {
        guard let old, elapsed.isFinite, elapsed > 0,
              readBytes >= old.readBytes, writtenBytes >= old.writtenBytes,
              reads >= old.reads, writes >= old.writes else { return nil }
        return StorageRates(readBytes: Double(readBytes - old.readBytes) / elapsed,
                            writtenBytes: Double(writtenBytes - old.writtenBytes) / elapsed,
                            reads: Double(reads - old.reads) / elapsed,
                            writes: Double(writes - old.writes) / elapsed)
    }
}

public struct StorageHealth: Codable, Sendable {
    public let status: String
    public let temperatureC: Double?
    public let percentageUsed, spare: Int?
    public let hours, mediaErrors, powerCycles, unsafeShutdowns: UInt64?

    init?(info: [String: Any], nvme: Bool) {
        guard let status = info["SMARTStatus"] as? String else { return nil }
        self.status = status
        // Device-specific values use NVMe units only on NVMe controllers.
        let data = nvme ? info["SMARTDeviceSpecificKeysMayVaryNotGuaranteed"] as? [String: NSNumber] : nil
        temperatureC = data?["TEMPERATURE"].flatMap { (223...473).contains($0.doubleValue) ? $0.doubleValue - 273.15 : nil }
        percentageUsed = data?["PERCENTAGE_USED"].flatMap { (0...255).contains($0.intValue) ? $0.intValue : nil }
        spare = data?["AVAILABLE_SPARE"].flatMap { (0...100).contains($0.intValue) ? $0.intValue : nil }
        func counter(_ key: String) -> UInt64? {
            guard data?[key + "_1"]?.uint64Value == 0 else { return nil }
            return data?[key + "_0"]?.uint64Value
        }
        hours = counter("POWER_ON_HOURS")
        mediaErrors = counter("MEDIA_ERRORS")
        powerCycles = counter("POWER_CYCLES")
        unsafeShutdowns = counter("UNSAFE_SHUTDOWNS")
    }
}

// One pending request per drive, never wait on diskutil on the shared sampling queue.
private final class HealthCache {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "PulseBar.storage.health", qos: .utility)
    private var entries: [UInt64: (next: TimeInterval, result: StorageHealth?)] = [:]

    func read(id: UInt64, device: String, nvme: Bool, now: TimeInterval) -> StorageHealth? {
        lock.lock()
        defer { lock.unlock() }
        let entry = entries[id]
        if now >= (entry?.next ?? 0) {
            entries[id] = (.infinity, entry?.result)
            queue.async { [weak self] in
                let result = Self.query(device: device, nvme: nvme)
                guard let self else { return }
                self.lock.lock()
                self.entries[id] = (ProcessInfo.processInfo.systemUptime + 300, result)
                self.lock.unlock()
            }
        }
        return entry?.result
    }

    private static func query(device: String, nvme: Bool) -> StorageHealth? {
        guard device.range(of: #"^disk[0-9]+$"#, options: .regularExpression) != nil else { return nil }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        task.arguments = ["info", "-plist", device]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 8) {
                if task.isRunning { task.terminate() }
            }
            let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard task.terminationStatus == 0,
                  let info = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any],
                  info["DeviceIdentifier"] as? String == device else { return nil }
            return StorageHealth(info: info, nvme: nvme)
        } catch { return nil }
    }
}

public final class StorageSampler {
    private var last: [UInt64: StorageCounters] = [:]
    private var lastTime: TimeInterval = 0
    private let health = HealthCache()

    public init() {}

    private struct Device {
        let id: UInt64
        let device, name: String
        let healthSupported, nvme: Bool
    }
    private var devices: [io_object_t: Device] = [:]
    private var drivers: [io_object_t] = []
    private var volumes: [MountedVolume] = []
    private var discovery: TimeInterval = -.infinity
    private func releaseDrivers() {
        for driver in drivers { IOObjectRelease(driver) }
        devices.removeAll()
        drivers.removeAll()
    }
    deinit { releaseDrivers() }

    public func sample(refreshVolumes: Bool = true) -> StorageMetrics {
        let now = ProcessInfo.processInfo.systemUptime
        var drives: [StorageDrive] = []
        let discover = now - discovery >= 10
        if discover {
            releaseDrivers()
            discovery = now
        } else {
            drives = drivers.compactMap { read($0, now: now) }
        }
        if refreshVolumes || discover { volumes = mounts(rediscover: discover) }
        var iterator: io_iterator_t = 0
        if discover && IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS {
            defer { IOObjectRelease(iterator) }
            while case let driver = IOIteratorNext(iterator), driver != 0 {
                if let drive = read(driver, now: now) {
                    drivers.append(driver)
                    drives.append(drive)
                } else { IOObjectRelease(driver) }
            }
        }
        last = Dictionary(uniqueKeysWithValues: drives.map { ($0.id, $0.counters) })
        lastTime = now
        return StorageMetrics(drives: drives.sorted { $0.device < $1.device }, volumes: volumes)
    }

    private func read(_ driver: io_object_t, now: TimeInterval) -> StorageDrive? {
        func property(_ entry: io_object_t, _ key: String) -> Any? {
            IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        if let cached = devices[driver] { return statistics(driver, device: cached, now: now) }
        var parent: io_registry_entry_t = 0, media: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(driver, kIOServicePlane, &parent) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(parent) }
        guard let connection = property(parent, "Protocol Characteristics") as? [String: Any],
              let bus = connection["Physical Interconnect"] as? String, bus != "Virtual Interface",
              IORegistryEntryGetChildEntry(driver, kIOServicePlane, &media) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(media) }
        // Key by media lifetime, not by BSD name. A replacement disk can reuse diskN.
        var id: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(media, &id) == KERN_SUCCESS,
              let device = property(media, "BSD Name") as? String else { return nil }
        let details = property(parent, "Device Characteristics") as? [String: Any]
        let nvme = property(parent, "NVMe SMART Capable") as? Bool == true
        let capable = nvme || property(parent, "SMART Capable") as? Bool == true
        let internalDevice = connection["Physical Interconnect Location"] as? String == "Internal"
        let descriptor = Device(id: id, device: device, name: details?["Product Name"] as? String ?? bus,
                                healthSupported: capable && (internalDevice || nvme), nvme: nvme)
        guard let drive = statistics(driver, device: descriptor, now: now) else { return nil }
        if internalDevice { devices[driver] = descriptor }
        return drive
    }

    private func statistics(_ driver: io_object_t, device d: Device, now: TimeInterval) -> StorageDrive? {
        guard let stats = IORegistryEntryCreateCFProperty(driver, "Statistics" as CFString,
                kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSDictionary,
              let read = stats["Bytes (Read)"] as? NSNumber, let write = stats["Bytes (Write)"] as? NSNumber,
              let reads = stats["Operations (Read)"] as? NSNumber,
              let writes = stats["Operations (Write)"] as? NSNumber else { return nil }
        let counters = StorageCounters(readBytes: read.uint64Value, writtenBytes: write.uint64Value,
                                       reads: reads.uint64Value, writes: writes.uint64Value)
        return StorageDrive(id: d.id, device: d.device, name: d.name,
                            counters: counters, rates: counters.rates(since: last[d.id], elapsed: now - lastTime),
                            health: d.healthSupported ? health.read(id: d.id, device: d.device, nvme: d.nvme, now: now) : nil)
    }

    private struct VolumeInfo {
        let uuid: String?
        let internalDevice: Bool?
        let image: Bool
        let physicalID: UInt64?
    }
    private lazy var session = DASessionCreate(nil)
    private var metadata: [String: VolumeInfo] = [:]

    // APFS containers expose virtual whole media. Match only a child of the
    // physical IOBlockStorageDriver, using the same registry identity as read().
    private func physicalID(_ disk: DADisk) -> UInt64? {
        var node = DADiskCopyIOMedia(disk)
        while node != 0 {
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(node, kIOServicePlane, &parent) == KERN_SUCCESS else {
                IOObjectRelease(node)
                return nil
            }
            if IOObjectConformsTo(parent, "IOBlockStorageDriver") != 0 {
                defer { IOObjectRelease(parent); IOObjectRelease(node) }
                var result: UInt64 = 0
                return IORegistryEntryGetRegistryEntryID(node, &result) == KERN_SUCCESS ? result : nil
            }
            IOObjectRelease(node)
            node = parent
        }
        return nil
    }

    private func info(_ device: String) -> VolumeInfo? {
        if let cached = metadata[device] { return cached }
        guard let session, let disk = DADiskCreateFromBSDName(nil, session, device),
              let fields = DADiskCopyDescription(disk) as? [String: Any] else { return nil }
        var uuid: String?
        if let value = fields[kDADiskDescriptionVolumeUUIDKey as String],
           CFGetTypeID(value as CFTypeRef) == CFUUIDGetTypeID() {
            uuid = CFUUIDCreateString(nil, (value as! CFUUID)) as String
        }
        let result = VolumeInfo(uuid: uuid, internalDevice: fields[kDADiskDescriptionDeviceInternalKey as String] as? Bool,
                                image: fields[kDADiskDescriptionDeviceProtocolKey as String] as? String == "Virtual Interface" ||
                                       fields[kDADiskDescriptionDeviceModelKey as String] as? String == "Disk Image",
                                physicalID: physicalID(disk))
        metadata[device] = result
        return result
    }

    // Only cached filesystem stats. A disconnected network mount must not block sampling.
    private func mounts(rediscover: Bool) -> [MountedVolume] {
        if rediscover { metadata.removeAll(keepingCapacity: true) }
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }
        var records = Array(repeating: statfs(), count: Int(count))
        let size = Int32(records.count * MemoryLayout<statfs>.stride)
        let actual = getfsstat(&records, size, MNT_NOWAIT)
        return records.prefix(max(0, Int(actual))).compactMap { record in
            guard record.f_flags & UInt32(MNT_DONTBROWSE) == 0, record.f_blocks > 0 else { return nil }
            let path = withUnsafeBytes(of: record.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let local = record.f_flags & UInt32(MNT_LOCAL) != 0
            guard path == "/" || (path.hasPrefix("/Volumes/") && path.split(separator: "/").count == 2) else { return nil }
            let device = withUnsafeBytes(of: record.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let details = local ? info(device) : nil
            guard details?.image != true else { return nil }
            let fs = withUnsafeBytes(of: record.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let (total, overflow) = record.f_blocks.multipliedReportingOverflow(by: UInt64(record.f_bsize))
            guard !overflow, total > 0, record.f_bavail <= record.f_blocks else { return nil }
            return MountedVolume(id: path, uuid: details?.uuid, internalDevice: details?.internalDevice,
                                 device: device.hasPrefix("/dev/") ? String(device.dropFirst(5)) : nil,
                                 physicalID: details?.physicalID, fileSystem: fs, local: local,
                                 total: total, available: record.f_bavail * UInt64(record.f_bsize))
        }
    }
}
