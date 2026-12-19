import Darwin
import Foundation
import Security
import SystemConfiguration
import FanControlIPC
import FanControlBridge

private func consoleUserID() -> UInt32? {
    var uid: uid_t = 0, gid: gid_t = 0
    guard let name = SCDynamicStoreCopyConsoleUser(nil, &uid, &gid) as String?,
          name != "loginwindow", uid > 0 else { return nil }
    return uid
}

private final class ClientAdmission {
    let expected: FanSignedIdentity
    private let requirement: SecRequirement
    init(expected: FanSignedIdentity) throws {
        self.expected = expected
        var value: SecRequirement?
        guard SecRequirementCreateWithString(expected.requirement as CFString, [], &value) == errSecSuccess,
              let value else { throw FanControlFailure(code: "signature_requirement", message: "客户端签名要求无效。") }
        requirement = value
    }
    func permits(_ connection: NSXPCConnection) -> Bool {
        guard let uid = consoleUserID(), connection.effectiveUserIdentifier == uid else { return false }
        // The OS also applies this requirement to every message on the connection, avoiding PID-only admission.
        var code: SecCode?
        let attributes = [kSecGuestAttributePid as String: connection.processIdentifier] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return false }
        return SecCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess
    }
}

private final class FanSession: NSObject, FanControlXPC {
    let id = UUID()
    weak var connection: NSXPCConnection?
    private let admission: ClientAdmission
    private let manager: FanLeaseManager
    private let queue: DispatchQueue
    init(connection: NSXPCConnection, admission: ClientAdmission, manager: FanLeaseManager, queue: DispatchQueue) {
        self.connection = connection; self.admission = admission; self.manager = manager; self.queue = queue
    }
    func getStatus(reply: @escaping (Data) -> Void) {
        execute(reply: reply) { FanControlResponse(status: try self.manager.status(owner: self.id)) }
    }
    func setAutomatic(fanIndex: Int, reply: @escaping (Data) -> Void) {
        execute(reply: reply) {
            try self.manager.setAutomatic(fan: fanIndex, owner: self.id)
            return FanControlResponse(status: try self.manager.status(owner: self.id))
        }
    }
    func setTargetRPM(fanIndex: Int, rpm: Double, reply: @escaping (Data) -> Void) {
        execute(reply: reply) {
            guard let connection = self.connection else { throw self.denied() }
            let target = try self.manager.setTarget(fan: fanIndex, rpm: rpm, owner: self.id,
                                                    uid: connection.effectiveUserIdentifier)
            return FanControlResponse(status: try self.manager.status(owner: self.id), appliedTarget: target)
        }
    }
    func takeOver(fanIndex: Int, observedRPM: Double, rpm: Double, reply: @escaping (Data) -> Void) {
        execute(reply: reply) {
            guard let connection = self.connection else { throw self.denied() }
            let target = try self.manager.setTarget(fan: fanIndex, rpm: rpm, owner: self.id,
                uid: connection.effectiveUserIdentifier, observedRPM: observedRPM)
            return FanControlResponse(status: try self.manager.status(owner: self.id), appliedTarget: target)
        }
    }
    func heartbeat(reply: @escaping (Data) -> Void) {
        execute(reply: reply) {
            self.manager.heartbeat(owner: self.id)
            return FanControlResponse(status: try self.manager.status(owner: self.id))
        }
    }
    private func execute(reply: @escaping (Data) -> Void, operation: @escaping () throws -> FanControlResponse) {
        queue.async {
            guard let connection = self.connection, self.admission.permits(connection) else {
                try? self.manager.disconnect(owner: self.id)
                reply(FanControlResponse(error: self.denied()).encoded())
                return
            }
            do {
                // Expire before processing even a heartbeat, not only on timer ticks.
                try self.manager.expire(consoleUID: consoleUserID())
                reply(try operation().encoded())
            }
            catch let error as FanControlFailure {
                let snapshot = try? self.manager.status(owner: self.id)
                reply(FanControlResponse(status: snapshot, error: error).encoded())
            }
            catch { reply(FanControlResponse(error: FanControlFailure(code: "operation", message: error.localizedDescription)).encoded()) }
        }
    }
    private func denied() -> FanControlFailure {
        FanControlFailure(code: "unauthorized", message: "客户端签名或当前控制台用户不符合要求。")
    }
}

private final class FanListener: NSObject, NSXPCListenerDelegate {
    private let admission: ClientAdmission
    private let manager: FanLeaseManager
    private let queue: DispatchQueue
    private var connections: [UUID: NSXPCConnection] = [:]
    private let lock = NSLock()
    init(admission: ClientAdmission, manager: FanLeaseManager, queue: DispatchQueue) {
        self.admission = admission; self.manager = manager; self.queue = queue
    }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard admission.permits(connection) else { return false }
        connection.setCodeSigningRequirement(admission.expected.requirement)
        let session = FanSession(connection: connection, admission: admission, manager: manager, queue: queue)
        connection.exportedInterface = NSXPCInterface(with: FanControlXPC.self)
        connection.exportedObject = session
        let id = session.id
        connection.invalidationHandler = { [weak self] in self?.disconnected(id) }
        connection.interruptionHandler = { [weak self] in self?.disconnected(id) }
        lock.lock(); connections[id] = connection; lock.unlock()
        connection.resume()
        return true
    }
    private func disconnected(_ id: UUID) {
        lock.lock(); connections.removeValue(forKey: id); lock.unlock()
        queue.async { [manager] in
            do { try manager.disconnect(owner: id) }
            catch { fputs("PulseBar fan helper: automatic restoration pending.\n", stderr) }
        }
    }
}

@main
struct FanHelperMain {
    static func main() {
        if CommandLine.arguments == [CommandLine.arguments[0], "--self-test"] {
            do { try FanHelperSelfTests.run(); return }
            catch { fputs("Fan helper mock self-test failed: \(error)\n", stderr); exit(1) }
        }
        // Not a sudo tool. Normal invocation is through the approved bundled SMAppService daemon.
        guard geteuid() == 0, CommandLine.arguments.count == 1 else {
            fputs("PulseBarFanHelper must be launched by its approved SMAppService daemon.\n", stderr)
            exit(1)
        }
        do {
            var bytes = [CChar](repeating: 0, count: 4096)
            guard pb_fc_own_executable_path(&bytes, UInt32(bytes.count)) == 0 else {
                throw FanControlFailure(code: "bundle_path", message: "无法定位嵌入式 helper。")
            }
            let helperURL = URL(fileURLWithPath: String(cString: bytes))
            let appURL = helperURL.deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
            let expectedURL = appURL.appendingPathComponent("Contents/Library/HelperTools/\(FanControlConfiguration.helperExecutable)")
            guard appURL.pathExtension == "app", helperURL == expectedURL else {
                throw FanControlFailure(code: "bundle_path", message: "helper 必须位于已签名的 PulseBar App 内。")
            }
            let app = try FanSigningPolicy.identity(at: appURL, expectedIdentifier: FanControlConfiguration.appIdentifier)
            let helper = try FanSigningPolicy.identity(at: helperURL, expectedIdentifier: FanControlConfiguration.helperIdentifier)
            guard app.teamIdentifier == helper.teamIdentifier else {
                throw FanControlFailure(code: "team_mismatch", message: "App/helper 签名团队不匹配。")
            }
            let admission = try ClientAdmission(expected: app)
            let queue = DispatchQueue(label: "com.local.pulsebar.fanhelper.serial", qos: .userInitiated)
            let manager = try FanLeaseManager(backend: SMCFanBackend(), journal: RootFanLeaseJournal(),
                                              now: { pb_fc_continuous_seconds() })
            let delegate = FanListener(admission: admission, manager: manager, queue: queue)
            let listener = NSXPCListener(machServiceName: FanControlConfiguration.helperIdentifier)
            listener.setConnectionCodeSigningRequirement(app.requirement)
            listener.delegate = delegate
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 1, repeating: 1)
            timer.setEventHandler {
                do { try manager.expire(consoleUID: consoleUserID()) }
                catch { fputs("PulseBar fan helper: automatic restoration will be retried.\n", stderr) }
            }
            timer.resume()
            var signals: [DispatchSourceSignal] = []
            for number in [SIGTERM, SIGINT, SIGQUIT] {
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
                source.setEventHandler {
                    do { try manager.shutdown(); exit(0) }
                    catch { fputs("PulseBar fan helper: pending lease retained for recovery.\n", stderr); exit(1) }
                }
                source.resume(); signals.append(source)
            }
            listener.resume()
            withExtendedLifetime((delegate, listener, manager, timer, signals)) { RunLoop.main.run() }
        } catch {
            fputs("PulseBar fan helper startup refused: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
