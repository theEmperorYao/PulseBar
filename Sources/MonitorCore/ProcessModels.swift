import Foundation

public struct ProcessIdentity: Hashable, Codable, Sendable {
    public let pid: Int32
    /// Microseconds since the Unix epoch, obtained from the kernel's BSD process info.
    public let startTime: UInt64
    public let uid: UInt32

    public init(pid: Int32, startTime: UInt64, uid: UInt32) {
        self.pid = pid
        self.startTime = startTime
        self.uid = uid
    }
}

public struct ProcessReading: Identifiable, Codable, Sendable {
    public var id: ProcessIdentity { identity }
    public let identity: ProcessIdentity
    public let name: String
    public let executablePath: String
    /// Percentage of whole-machine CPU capacity; individual cores are shown on a separate 0–100% basis.
    public let cpuPercent: Double
    public let residentBytes: UInt64
    public let canTerminate: Bool
    public let restrictionReason: String?
    /// False when macOS allowed metadata inspection but denied task counters.
    public let hasResourceAccess: Bool
    public var cpuWatts: Double?
    public let footprint, diskRead, diskWritten: UInt64?
    public let threads, runningThreads, parentPID: Int32?

    public init(identity: ProcessIdentity, name: String, executablePath: String,
                cpuPercent: Double, residentBytes: UInt64, canTerminate: Bool,
                restrictionReason: String?, hasResourceAccess: Bool = true,
                threads: Int32? = nil, runningThreads: Int32? = nil, parentPID: Int32? = nil,
                footprint: UInt64? = nil, diskRead: UInt64? = nil, diskWritten: UInt64? = nil) {
        self.footprint = footprint
        self.diskRead = diskRead
        self.diskWritten = diskWritten
        self.threads = threads
        self.runningThreads = runningThreads
        self.parentPID = parentPID
        self.identity = identity
        self.name = name
        self.executablePath = executablePath
        self.cpuPercent = cpuPercent
        self.residentBytes = residentBytes
        self.canTerminate = canTerminate
        self.restrictionReason = restrictionReason
        self.hasResourceAccess = hasResourceAccess
    }
}

public enum ProcessAction: String, Sendable {
    case quit
    case terminate
    case forceKill
}

public enum ProcessControlError: Error, LocalizedError, Equatable {
    case processExited
    case identityChanged
    case restricted(String)
    case normalQuitUnavailable
    case quitRejected
    case systemError(Int32)

    public var errorDescription: String? {
        switch self {
        case .processExited: return "进程已退出，请刷新列表。"
        case .identityChanged: return "进程身份已变化，已取消操作。请重新选择进程。"
        case .restricted(let reason): return reason
        case .normalQuitUnavailable: return "这个进程不是可正常退出的应用，请使用结束进程。"
        case .quitRejected: return "应用未接受退出请求，可能正在等待保存或用户确认。"
        case .systemError(let code): return "操作失败：\(String(cString: strerror(code)))（\(code)）"
        }
    }
}
