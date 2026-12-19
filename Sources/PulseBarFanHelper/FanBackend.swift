import Darwin
import Foundation
import FanControlIPC
import FanControlBridge

protocol FanHardwareBackend: AnyObject {
    func capabilities() throws -> [FanControlCapability]
    func automatic(fan: Int) throws
    func target(fan: Int, rpm: Double) throws -> Double
}

final class SMCFanBackend: FanHardwareBackend {
    private let handle: OpaquePointer
    init() throws {
        var status: Int32 = 0
        guard let value = pb_fc_open(&status) else { throw Self.failure(status) }
        handle = value
    }
    deinit { pb_fc_close(handle) }
    func capabilities() throws -> [FanControlCapability] {
        var count: Int32 = 0
        let status = pb_fc_fan_count(handle, &count)
        guard status == 0 else { throw Self.failure(status) }
        return try (0..<Int(count)).map { index in
            var value = PBFCFan()
            let result = pb_fc_read_fan(handle, Int32(index), &value)
            guard result == 0 else { throw Self.failure(result) }
            let name = count == 2 ? (index == 0 ? "左风扇" : "右风扇") : "风扇 \(index + 1)"
            return FanControlCapability(id: index, name: name, currentRPM: value.current_rpm,
                minimumRPM: value.minimum_rpm, maximumRPM: value.maximum_rpm,
                mode: value.mode == 0 ? .automatic : value.mode == 1 ? .manual : .unknown,
                targetRPM: value.supports_control != 0 ? value.target_rpm : nil,
                canControl: value.supports_control != 0,
                unavailableReason: value.supports_control != 0 ? nil : "该风扇的模式、目标或硬件范围不受支持。")
        }
    }
    func automatic(fan: Int) throws {
        guard fan >= 0, fan < 10 else { throw FanControlFailure(code: "fan_index", message: "风扇编号无效。") }
        let status = pb_fc_set_automatic(handle, Int32(fan))
        guard status == 0 else { throw operationFailure(status, fan: fan) }
    }
    func target(fan: Int, rpm: Double) throws -> Double {
        guard fan >= 0, fan < 10 else { throw FanControlFailure(code: "fan_index", message: "风扇编号无效。") }
        var effective: Double = 0
        let status = pb_fc_set_target(handle, Int32(fan), rpm, &effective)
        guard status == 0 else { throw operationFailure(status, fan: fan) }
        return effective
    }
    private func operationFailure(_ status: Int32, fan: Int) -> FanControlFailure {
        let report = pb_fc_last_report(handle)
        guard report.step > 0 else { return Self.failure(status) }
        let key = "F\(fan)" + (report.step <= 2 ? "Md" : "Tg")
        let unit = report.step <= 2 ? "" : " RPM"
        if report.mismatch != 0 {
            return FanControlFailure(code: "readback_\(key)",
                message: String(format: "%@ 读回不一致，要求 %.0f%@，实际读回 %.0f%@。", key, report.requested, unit, report.observed, unit))
        }
        let action = report.step % 2 == 1 ? "写入" : "读取"
        let detail = UInt32(bitPattern: status) == 0xe00002e2 ? "系统拒绝" : "操作失败，"
        return FanControlFailure(code: "smc_\(key)_\(report.step)",
            message: String(format: "%@%@ %@（0x%08x）。", detail, action, key, status))
    }
    private static func failure(_ status: Int32) -> FanControlFailure {
        FanControlFailure(code: "smc_\(UInt32(bitPattern: status))",
                          message: String(format: "AppleSMC 操作失败（0x%08x），没有确认应用成功。", status))
    }
}

struct FanExpectedState: Codable, Equatable {
    let targetRPM: Double
    // Present only while a two-step mode/target operation is in flight.
    let previousTargetRPM: Double?
    init(targetRPM: Double, previousTargetRPM: Double? = nil) {
        self.targetRPM = targetRPM; self.previousTargetRPM = previousTargetRPM
    }
    var isValid: Bool {
        targetRPM.isFinite && targetRPM > 0 && targetRPM <= 30000 &&
        (previousTargetRPM == nil || (previousTargetRPM!.isFinite && previousTargetRPM! >= 0 && previousTargetRPM! <= 30000))
    }
    func matches(_ target: Double) -> Bool {
        target.isFinite && (abs(target - targetRPM) <= 1 || previousTargetRPM.map { abs(target - $0) <= 1 } == true)
    }
}

protocol FanLeaseJournal: AnyObject {
    func load() throws -> [Int: FanExpectedState]
    func store(_ fans: [Int: FanExpectedState]) throws
}

/// Fixed internal root-owned journal. No file/path input is exposed through XPC.
final class RootFanLeaseJournal: FanLeaseJournal {
    private let directory = URL(fileURLWithPath: "/var/db/com.local.pulsebar.fanhelper", isDirectory: true)
    private var file: URL { directory.appendingPathComponent("owned-fans.json") }
    private struct Record: Codable {
        let schema: Int
        let owner: String
        let fans: [Int: FanExpectedState]
    }

    func load() throws -> [Int: FanExpectedState] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [:] }
        try verifyDirectory()
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW)
        if fd < 0, errno == ENOENT { return [:] }
        guard fd >= 0 else { throw failure() }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == 0,
              info.st_nlink == 1, (info.st_mode & 0o077) == 0, info.st_size > 0, info.st_size <= 16384 else { throw failure() }
        var bytes = [UInt8](repeating: 0, count: Int(info.st_size))
        let count = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        guard count == bytes.count else { throw failure() }
        let record = try JSONDecoder().decode(Record.self, from: Data(bytes))
        guard record.schema == 2, record.owner == FanControlConfiguration.helperIdentifier,
              record.fans.count <= 10, record.fans.allSatisfy({ $0.key >= 0 && $0.key < 10 && $0.value.isValid }) else { throw failure() }
        return record.fans
    }

    func store(_ fans: [Int: FanExpectedState]) throws {
        guard geteuid() == 0 else { throw failure() }
        if fans.isEmpty {
            guard FileManager.default.fileExists(atPath: directory.path) else { return }
            try verifyDirectory()
            if unlink(file.path) != 0, errno != ENOENT { throw failure() }
            return
        }
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                     attributes: [.posixPermissions: 0o700])
        }
        try verifyDirectory()
        let data = try JSONEncoder().encode(Record(schema: 2, owner: FanControlConfiguration.helperIdentifier,
                                                  fans: fans))
        try data.write(to: file, options: .atomic)
        guard chmod(file.path, 0o600) == 0 else { throw failure() }
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw failure() }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw failure() }
    }

    private func verifyDirectory() throws {
        var info = stat()
        guard lstat(directory.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == 0, (info.st_mode & 0o077) == 0 else { throw failure() }
    }
    private func failure() -> FanControlFailure {
        FanControlFailure(code: "lease_journal", message: "无法安全读取或保存风扇控制租约，已拒绝手动控制。")
    }
}
