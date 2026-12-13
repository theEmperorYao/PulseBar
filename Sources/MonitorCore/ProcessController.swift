import AppKit
import Darwin
import Foundation
import ProcessBridge

public final class ProcessController {
    public init() {}

    /// Re-reads kernel identity and permissions. Never escalates a rejected normal quit to a signal.
    @MainActor
    public func perform(_ action: ProcessAction, on identity: ProcessIdentity) throws {
        var info = PBProcessInfo()
        guard pb_read_process(identity.pid, &info) != 0 else { throw ProcessControlError.processExited }
        guard info.start_time_us == identity.startTime, info.uid == identity.uid else {
            throw ProcessControlError.identityChanged
        }
        let reason = pb_process_restriction(&info)
        if let message = Self.restrictionMessage(reason) { throw ProcessControlError.restricted(message) }
        if action == .quit {
            guard let app = NSRunningApplication(processIdentifier: identity.pid), !app.isTerminated else {
                throw ProcessControlError.normalQuitUnavailable
            }
            // NSRunningApplication refers to this app instance. Still recheck before its native quit request.
            var fresh = PBProcessInfo()
            guard pb_read_process(identity.pid, &fresh) != 0 else { throw ProcessControlError.processExited }
            guard fresh.start_time_us == identity.startTime, fresh.uid == identity.uid else {
                throw ProcessControlError.identityChanged
            }
            if let message = Self.restrictionMessage(pb_process_restriction(&fresh)) {
                throw ProcessControlError.restricted(message)
            }
            guard app.terminate() else { throw ProcessControlError.quitRejected }
            return
        }
        var restriction: Int32 = 0
        let signalNumber = action == .forceKill ? SIGKILL : SIGTERM
        let code = pb_signal_process(identity.pid, identity.startTime, identity.uid, signalNumber, &restriction)
        switch code {
        case 0: return
        case ESRCH: throw ProcessControlError.processExited
        case ESTALE: throw ProcessControlError.identityChanged
        case EPERM:
            throw ProcessControlError.restricted(Self.restrictionMessage(restriction) ?? "没有权限结束这个进程。")
        default: throw ProcessControlError.systemError(Int32(code))
        }
    }

    static func restrictionMessage(_ code: Int32) -> String? {
        switch code {
        case 0: return nil
        case 1: return "系统关键进程不可操作。"
        case 2: return "只能管理当前用户的进程。"
        case 3: return "不能从监控列表结束 PulseBar 自身。"
        case 4: return "不能结束 PulseBar 的父级进程。"
        case 5: return "进程正在退出或已成为僵尸进程。"
        case 6: return "系统服务受保护，不允许在此结束。"
        default: return "无法核实进程身份，已禁用结束操作。"
        }
    }
}
