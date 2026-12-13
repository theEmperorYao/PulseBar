import Combine
import Foundation
import ServiceManagement

/// Pure ordering gate; no XPC, service registration, or hardware access.
public struct FanReplyOrderingGate: Sendable {
    public private(set) var generation: UInt64 = 0
    public private(set) var revision: UInt64 = 0
    public private(set) var nextID: UInt64 = 0
    public private(set) var lastAcceptedID: UInt64 = 0
    public struct Ticket: Sendable { public let generation: UInt64; public let revision: UInt64; public let id: UInt64 }
    public init() {}
    public mutating func invalidate() { generation &+= 1; revision &+= 1; lastAcceptedID = 0 }
    public mutating func issue(control: Bool) -> Ticket {
        if control { revision &+= 1 }
        nextID &+= 1
        return Ticket(generation: generation, revision: revision, id: nextID)
    }
    public mutating func accept(_ ticket: Ticket) -> Bool {
        guard ticket.generation == generation, ticket.revision == revision, ticket.id >= lastAcceptedID else { return false }
        lastAcceptedID = ticket.id
        return true
    }
    public func matches(_ ticket: Ticket) -> Bool { ticket.generation == generation && ticket.revision == revision }
}

@MainActor
public final class FanControlClient: ObservableObject {
    @Published public private(set) var authorization: FanAuthorizationState = .notRegistered
    @Published public private(set) var status: FanControlStatus?
    @Published public private(set) var message: String?
    @Published public private(set) var isBusy = false
    private enum RequestKind { case status, control, heartbeat }
    private var connection: NSXPCConnection?
    private var heartbeatTimer: Timer?
    private var ownsLease = false
    private var ordering = FanReplyOrderingGate()
    private var controlRequestID: UInt64?
    private var foregroundRequestID: UInt64?
    private var pending: [UInt64: DispatchWorkItem] = [:]
    private let appURL: URL

    public init(appURL: URL = Bundle.main.bundleURL) {
        self.appURL = appURL
        refreshAuthorization()
    }
    deinit { heartbeatTimer?.invalidate(); pending.values.forEach { $0.cancel() }; connection?.invalidate() }

    public func refreshAuthorization() {
        do {
            _ = try signingIdentities()
            switch SMAppService.daemon(plistName: FanControlConfiguration.daemonPlist).status {
            case .notRegistered: authorization = .notRegistered
            case .requiresApproval: authorization = .requiresApproval
            case .enabled: authorization = .enabled
            case .notFound:
                // ServiceManagement may report notFound before first registration even with a valid bundled daemon.
                authorization = validBundledDaemonPlist() ? .notRegistered : .unavailable
            @unknown default: authorization = .unavailable
            }
            if authorization != .enabled { closeConnection() }
        } catch {
            authorization = .signatureRequired
            closeConnection()
            message = error.localizedDescription
        }
    }

    /// Explicit in-app enable action only; never called by launch, refresh or diagnostics.
    public func requestRegistration() {
        guard controlRequestID == nil else { return }
        do {
            _ = try signingIdentities()
            guard validBundledDaemonPlist() else { throw FanControlFailure(code: "daemon_plist", message: "随 App 分发的风扇服务配置缺失或不匹配。") }
            try SMAppService.daemon(plistName: FanControlConfiguration.daemonPlist).register()
            refreshAuthorization()
            message = authorization == .requiresApproval ? "请在自动打开的系统设置中批准 PulseBar 风扇控制服务。" : nil
            if authorization == .requiresApproval { openApprovalSettings() }
        } catch {
            refreshAuthorization()
            message = error.localizedDescription
            let value = error as NSError
            // Legacy domain literal avoids linking the pre-SMAppService deprecated constant on macOS 14.
            var permissionFailure = value.domain == "kSMErrorDomainFramework" && (value.code == Int(kSMErrorAuthorizationFailure) || value.code == Int(kSMErrorLaunchDeniedByUser))
            if #available(macOS 15.0, *) { permissionFailure = permissionFailure || (value.domain == SMAppServiceErrorDomain && value.code == 1) }
            if authorization == .requiresApproval || permissionFailure {
                openApprovalSettings()
            }
        }
    }
    public func openApprovalSettings() { SMAppService.openSystemSettingsLoginItems() }
    public func refreshStatus() { request(kind: .status) { $0.getStatus(reply: $1) } }
    public func setAutomatic(fanIndex: Int) { request(kind: .control) { $0.setAutomatic(fanIndex: fanIndex, reply: $1) } }
    public func setTargetRPM(fanIndex: Int, rpm: Double) {
        guard controlRequestID == nil else { return }
        guard rpm.isFinite, rpm > 0 else { message = "手动目标必须是大于零的有限转速。"; return }
        request(kind: .control) { $0.setTargetRPM(fanIndex: fanIndex, rpm: rpm, reply: $1) }
    }
    public func disconnect() { closeConnection() }

    private func closeConnection() {
        ordering.invalidate()
        pending.values.forEach { $0.cancel() }; pending.removeAll()
        heartbeatTimer?.invalidate(); heartbeatTimer = nil
        ownsLease = false; status = nil; isBusy = false
        controlRequestID = nil; foregroundRequestID = nil
        let old = connection; connection = nil; old?.invalidate()
    }

    private func validBundledDaemonPlist() -> Bool {
        let url = appURL.appendingPathComponent("Contents/Library/LaunchDaemons/\(FanControlConfiguration.daemonPlist)")
        guard let data = try? Data(contentsOf: url), data.count <= 65536,
              let value = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              value["Label"] as? String == FanControlConfiguration.helperIdentifier,
              value["BundleProgram"] as? String == "Contents/Library/HelperTools/\(FanControlConfiguration.helperExecutable)",
              let services = value["MachServices"] as? [String: Any],
              services[FanControlConfiguration.helperIdentifier] as? Bool == true else { return false }
        return true
    }

    private func signingIdentities() throws -> (FanSignedIdentity, FanSignedIdentity) {
        let app = try FanSigningPolicy.identity(at: appURL, expectedIdentifier: FanControlConfiguration.appIdentifier)
        let helperURL = appURL.appendingPathComponent("Contents/Library/HelperTools/\(FanControlConfiguration.helperExecutable)")
        let helper = try FanSigningPolicy.identity(at: helperURL, expectedIdentifier: FanControlConfiguration.helperIdentifier)
        guard helper.teamIdentifier == app.teamIdentifier else { throw FanControlFailure(code: "team_mismatch", message: "App 与风扇控制服务的开发者签名不一致。") }
        return (app, helper)
    }

    private func activeConnection() throws -> NSXPCConnection {
        refreshAuthorization()
        guard authorization == .enabled else { throw FanControlFailure(code: "not_enabled", message: message ?? authorization.title) }
        if let connection { return connection }
        let (_, helper) = try signingIdentities()
        let value = NSXPCConnection(machServiceName: FanControlConfiguration.helperIdentifier, options: .privileged)
        value.remoteObjectInterface = NSXPCInterface(with: FanControlXPC.self)
        value.setCodeSigningRequirement(helper.requirement)
        let generation = ordering.generation
        value.invalidationHandler = { [weak self] in
            Task { @MainActor in
                guard let self, self.ordering.generation == generation else { return }
                self.closeConnection()
                self.message = "风扇控制连接已关闭；服务会核实并恢复本连接仍持有的风扇。"
            }
        }
        value.interruptionHandler = { [weak self] in
            Task { @MainActor in
                guard let self, self.ordering.generation == generation else { return }
                self.closeConnection()
                self.message = "风扇控制连接中断，手动租约已停止续期。"
            }
        }
        connection = value; value.resume()
        return value
    }

    private func request(kind: RequestKind, _ send: (FanControlXPC, @escaping (Data) -> Void) -> Void) {
        // A background status/heartbeat may not overlap a user control request.
        guard controlRequestID == nil else { return }
        if kind == .heartbeat && !ownsLease { return }
        do {
            let value = try activeConnection()
            let ticket = ordering.issue(control: kind == .control)
            if kind == .control {
                // Older read/heartbeat completions must neither update state nor retain timeouts.
                pending.values.forEach { $0.cancel() }; pending.removeAll()
                controlRequestID = ticket.id
            }
            if kind != .heartbeat { foregroundRequestID = ticket.id; isBusy = true }
            let timeout = DispatchWorkItem { [weak self] in
                guard let self, self.pending[ticket.id] != nil, self.ordering.matches(ticket) else { return }
                self.closeConnection()
                if kind != .heartbeat { self.message = "风扇控制服务响应超时，连接已关闭，手动租约停止续期。" }
            }
            pending[ticket.id] = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: timeout)
            guard let proxy = value.remoteObjectProxyWithErrorHandler({ [weak self] error in
                Task { @MainActor in self?.failed(error, ticket: ticket, kind: kind) }
            }) as? FanControlXPC else { throw FanControlFailure(code: "proxy", message: "无法连接风扇控制服务。") }
            send(proxy) { [weak self] data in
                Task { @MainActor in self?.receive(data, ticket: ticket, kind: kind) }
            }
        } catch { closeConnection(); message = error.localizedDescription }
    }

    private func complete(_ ticket: FanReplyOrderingGate.Ticket, kind: RequestKind) {
        pending.removeValue(forKey: ticket.id)?.cancel()
        if controlRequestID == ticket.id { controlRequestID = nil }
        if kind != .heartbeat, foregroundRequestID == ticket.id { foregroundRequestID = nil; isBusy = false }
    }
    private func failed(_ error: Error, ticket: FanReplyOrderingGate.Ticket, kind: RequestKind) {
        guard ordering.matches(ticket), pending[ticket.id] != nil else { return }
        complete(ticket, kind: kind)
        closeConnection()
        if kind != .heartbeat { message = error.localizedDescription }
    }
    private func receive(_ data: Data, ticket: FanReplyOrderingGate.Ticket, kind: RequestKind) {
        guard pending[ticket.id] != nil else { return }
        complete(ticket, kind: kind)
        guard ordering.accept(ticket) else { return }
        do {
            guard data.count <= 65536 else { throw FanControlFailure(code: "response_size", message: "服务返回了无效数据。") }
            let response = try JSONDecoder().decode(FanControlResponse.self, from: data)
            if let error = response.error {
                if kind != .heartbeat { message = error.message }
                else { closeConnection() }
                return
            }
            if let newStatus = response.status { status = newStatus }
            ownsLease = (response.status?.leaseRemainingSeconds ?? 0) > 0
            if kind != .heartbeat {
                if let target = response.appliedTarget {
                    message = target.wasClamped ? String(format: "目标已按硬件范围调整为 %.0f rpm。", target.effectiveRPM)
                        : String(format: "目标已应用：%.0f rpm。", target.effectiveRPM)
                } else if kind == .control { message = nil }
            }
            updateHeartbeat()
        } catch { closeConnection(); if kind != .heartbeat { message = error.localizedDescription } }
    }
    private func updateHeartbeat() {
        guard ownsLease else { heartbeatTimer?.invalidate(); heartbeatTimer = nil; return }
        guard heartbeatTimer == nil else { return }
        let timer = Timer(timeInterval: FanControlConfiguration.heartbeatSeconds, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.request(kind: .heartbeat) { $0.heartbeat(reply: $1) } }
        }
        RunLoop.main.add(timer, forMode: .common)
        heartbeatTimer = timer
    }
}
