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
    @Published public private(set) var profiles: [Int: FanProfile] = [:]
    // Slider events may arrive faster than the authenticated helper can reply.
    // Retain only the newest requested RPM per fan and never overlap requests.
    @Published public private(set) var sliderTargets: [Int: Int] = [:]
    private var sliderTimer: Timer?
    private var lastSliderWrite = -Double.infinity
    private var sliderFan: Int?
    private var singleControl: Int?
    private var planned: [(Int, Double)] = []
    private var confirmed: [Int: Double] = [:]
    private var readings: [String: Double] = [:]
    private var peak: Double?
    private var sampleTime = Date.distantPast
    private var safe: Bool {
        FanSafety.allows(cpu: readings[""], peak: peak, serious: ProcessInfo.processInfo.thermalState.rawValue >= 2,
                         age: Date().timeIntervalSince(sampleTime))
    }

    public func sample(temperatures: [String: Double], peak: Double?, time: Date) {
        readings = temperatures
        self.peak = peak
        sampleTime = time
        guard !profiles.isEmpty else { return }
        guard safe else { stopForSafety(); return }
        guard !isBusy, planned.isEmpty, sliderTargets.isEmpty, let status else { return }
        for fan in status.fans {
            guard let rule = profiles[fan.id], rule.kind != .fixed else { continue }
            guard let target = rule.target(fan, temperature: temperatures[rule.sensor]) else {
                stopForSafety(); return
            }
            if abs(target - (confirmed[fan.id] ?? 0)) >= 50 || (target == fan.maximumRPM && confirmed[fan.id] != target) {
                planned.append((fan.id, target))
            }
        }
        sendNext()
    }

    public func moveSlider(fanIndex: Int, rpm: Int) {
        guard !repairing, let fan = status?.fans.first(where: { $0.id == fanIndex }),
              fan.canControl, rpm > 0, Double(rpm) >= fan.minimumRPM,
              Double(rpm) <= fan.maximumRPM else { return }
        guard safe else { stopForSafety(); return }
        sliderTargets[fanIndex] = rpm
        pumpSlider()
    }

    private func pumpSlider() {
        guard !sliderTargets.isEmpty else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - lastSliderWrite
        if isBusy || !planned.isEmpty || elapsed < 0.12 {
            guard sliderTimer == nil else { return }
            let timer = Timer(timeInterval: elapsed.isFinite ? max(0.025, 0.12 - elapsed) : 0.025, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    self?.sliderTimer = nil
                    self?.pumpSlider()
                }
            }
            sliderTimer = timer
            RunLoop.main.add(timer, forMode: .common)
            return
        }
        guard safe else { stopForSafety(); return }
        guard let id = sliderTargets.keys.sorted().first, let rpm = sliderTargets[id] else { return }
        guard let fan = status?.fans.first(where: { $0.id == id }), fan.canControl else {
            cancelSlider()
            return
        }
        if confirmed[id] == Double(rpm), profiles[id]?.fixedRPM == rpm {
            sliderTargets[id] = nil
            pumpSlider()
            return
        }
        lastSliderWrite = ProcessInfo.processInfo.systemUptime
        sliderFan = id
        var rule = FanProfile()
        rule.kind = .fixed
        rule.fixedRPM = rpm
        profiles[id] = rule
        singleControl = id
        setTargetRPM(fanIndex: id, rpm: Double(rpm))
    }

    private func cancelSlider() {
        sliderTimer?.invalidate()
        sliderTimer = nil
        sliderFan = nil
        if !sliderTargets.isEmpty { sliderTargets.removeAll() }
    }

    public func confirmTakeover(fanIndex: Int, observedRPM: Double, rpm: Int) {
        guard !isBusy, let fan = status?.fans.first(where: { $0.id == fanIndex }),
              fan.takeoverRPM == observedRPM, rpm > 0,
              Double(rpm) >= fan.minimumRPM, Double(rpm) <= fan.maximumRPM else {
            message = "风扇状态已变化，请重新检查。"
            return
        }
        guard safe else { message = "温度过高或采样已过期，请等待新读数。"; return }
        var profile = FanProfile()
        profile.kind = .fixed
        profile.fixedRPM = rpm
        profiles[fanIndex] = profile
        singleControl = fanIndex
        request(kind: .control) { $0.takeOver(fanIndex: fanIndex, observedRPM: observedRPM, rpm: Double(rpm), reply: $1) }
    }

    public func applyFixedRPM(_ rpm: Int, fanIndex: Int) {
        var profile = FanProfile()
        profile.kind = .fixed
        profile.fixedRPM = rpm
        apply(profile, to: [fanIndex])
    }

    public func applyFixedSet(_ speeds: [Int: Int]) {
        guard !isBusy, let status, !speeds.isEmpty, status.fans.count == speeds.count else { return }
        guard safe else { message = "温度过高或采样已过期，请等待新读数。"; return }
        var rules = [Int: FanProfile]()
        for fan in status.fans {
            guard let rpm = speeds[fan.id], fan.canControl, rpm > 0,
                  Double(rpm) >= fan.minimumRPM, Double(rpm) <= fan.maximumRPM else {
                message = "方案与当前可调范围或控制权限不匹配。"
                return
            }
            var rule = FanProfile()
            rule.kind = .fixed
            rule.fixedRPM = rpm
            rules[fan.id] = rule
        }
        cancelSlider()
        profiles = rules
        singleControl = nil
        planned = status.fans.compactMap { fan in speeds[fan.id].map { (fan.id, Double($0)) } }
        sendNext()
    }

    public func apply(_ rule: FanProfile, to ids: [Int]) {
        guard !isBusy, let status, !ids.isEmpty, rule.valid else { return }
        if rule.fixedRPM != nil && ids.count != 1 { return }
        guard safe else { message = "温度过高或采样已过期，请等待新读数。"; return }
        let targets: [(Int, Double)] = ids.compactMap { id in
            guard let fan = status.fans.first(where: { $0.id == id }),
                  let target = rule.target(fan, temperature: readings[rule.sensor]) else { return nil }
            return (id, target)
        }
        guard targets.count == ids.count else { message = "风扇或所选传感器不可用。"; return }
        cancelSlider()
        for id in ids { profiles[id] = rule }
        singleControl = ids.count == 1 ? ids.first : nil
        planned = targets
        sendNext()
    }

    private func sendNext() {
        guard !planned.isEmpty else { return }
        guard safe else { stopForSafety(); return }
        let (id, rpm) = planned.removeFirst()
        setTargetRPM(fanIndex: id, rpm: rpm)
    }
    private func stopForSafety() {
        closeConnection()
        message = "温度过高、传感器失效或采样超时，已停止接管并请求恢复系统自动。"
    }

    @Published public private(set) var repairing = false
    @Published public private(set) var connectionFailed = false
    func validateService() throws {
        _ = try signingIdentities()
        guard validBundledDaemonPlist() else {
            throw FanControlFailure(code: "daemon_plist", message: "辅助服务配置缺失或不匹配。")
        }
    }
    func beginRepair() -> Bool {
        guard !repairing, !isBusy, connectionFailed, authorization == .enabled,
              profiles.isEmpty, !ownsLease, status == nil else { return false }
        repairing = true
        closeConnection()
        message = "正在更新风扇辅助服务…"
        return true
    }
    func finishRepair(error: Error?) {
        repairing = false
        refreshAuthorization()
        if authorization == .signatureRequired { return }
        if authorization == .requiresApproval {
            message = "请在系统设置中批准 PulseBar 辅助服务，返回后将重新检查。"
            openApprovalSettings()
        } else if let error {
            message = "更新辅助服务失败，" + error.localizedDescription
        } else if authorization == .enabled {
            message = "正在验证新版服务连接…"
            refreshStatus()
        } else {
            message = "辅助服务尚未就绪，请重新启用。"
        }
    }
    private func connectionLost() {
        let wasControlling = ownsLease || !profiles.isEmpty
        closeConnection()
        connectionFailed = true
        message = wasControlling ? "连接中断，已停止续期。请核对风扇是否恢复自动。" :
            "系统已授权，但未连上风扇服务。若刚升级 PulseBar，请更新辅助服务。"
    }

    private enum RequestKind { case status, control, heartbeat }
    private var connection: NSXPCConnection?
    private var heartbeatTimer: Timer?
    private var ownsLease = false
    private var ordering = FanReplyOrderingGate()
    private var controlRequestID: UInt64?
    private var foregroundRequestID: UInt64?
    private var pending: [UInt64: DispatchWorkItem] = [:]
    private let appURL: URL

    #if DEBUG
    private var mock: FanControlXPC?
    init(mock: FanControlXPC, status: FanControlStatus) {
        appURL = Bundle.main.bundleURL
        self.mock = mock
        self.status = status
        authorization = .enabled
    }
    #endif
    public init(appURL: URL = Bundle.main.bundleURL) {
        self.appURL = appURL
        refreshAuthorization()
    }
    deinit { sliderTimer?.invalidate(); heartbeatTimer?.invalidate(); pending.values.forEach { $0.cancel() }; connection?.invalidate() }

    public func refreshAuthorization() {
        guard !repairing else { return }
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
        guard !repairing, controlRequestID == nil else { return }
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
    public func setAutomatic(fanIndex: Int) {
        guard !isBusy else { return }
        sliderTargets[fanIndex] = nil
        profiles[fanIndex] = nil
        confirmed[fanIndex] = nil
        singleControl = fanIndex
        request(kind: .control) { $0.setAutomatic(fanIndex: fanIndex, reply: $1) }
    }
    private func setTargetRPM(fanIndex: Int, rpm: Double) {
        guard !repairing, controlRequestID == nil else { return }
        guard rpm.isFinite, rpm > 0 else { message = "手动目标必须是大于零的有限转速。"; return }
        request(kind: .control) { $0.setTargetRPM(fanIndex: fanIndex, rpm: rpm, reply: $1) }
    }
    public func disconnect() { closeConnection() }

    private func closeConnection() {
        cancelSlider()
        singleControl = nil
        profiles = [:]; planned.removeAll(); confirmed.removeAll()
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
        // XPC enforces the peer requirement on the connection. Rechecking both
        // bundles on the main thread for every slider packet stalls tracking.
        if let connection, authorization == .enabled { return connection }
        refreshAuthorization()
        guard authorization == .enabled else { throw FanControlFailure(code: "not_enabled", message: message ?? authorization.title) }
        let (_, helper) = try signingIdentities()
        let value = NSXPCConnection(machServiceName: FanControlConfiguration.helperIdentifier, options: .privileged)
        value.remoteObjectInterface = NSXPCInterface(with: FanControlXPC.self)
        value.setCodeSigningRequirement(helper.requirement)
        let generation = ordering.generation
        value.invalidationHandler = { [weak self] in
            Task { @MainActor in
                guard let self, self.ordering.generation == generation else { return }
                self.connectionLost()
            }
        }
        value.interruptionHandler = { [weak self] in
            Task { @MainActor in
                guard let self, self.ordering.generation == generation else { return }
                self.connectionLost()
            }
        }
        connection = value; value.resume()
        return value
    }

    private func request(kind: RequestKind, _ send: (FanControlXPC, @escaping (Data) -> Void) -> Void) {
        // A background status/heartbeat may not overlap a user control request.
        guard !repairing, controlRequestID == nil else { return }
        if kind == .heartbeat && !ownsLease { return }
        if kind == .heartbeat && !safe { stopForSafety(); return }
        do {
            #if DEBUG
            if let mock {
                let ticket = ordering.issue(control: kind == .control)
                if kind == .control { controlRequestID = ticket.id }
                if kind != .heartbeat { foregroundRequestID = ticket.id; isBusy = true }
                pending[ticket.id] = DispatchWorkItem {}
                send(mock) { [weak self] data in self?.receive(data, ticket: ticket, kind: kind) }
                return
            }
            #endif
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
                self.connectionLost()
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
        connectionLost()
    }
    private func receive(_ data: Data, ticket: FanReplyOrderingGate.Ticket, kind: RequestKind) {
        guard pending[ticket.id] != nil else { return }
        complete(ticket, kind: kind)
        guard ordering.accept(ticket) else { return }
        do {
            guard data.count <= 65536 else { throw FanControlFailure(code: "response_size", message: "服务返回了无效数据。") }
            let response = try JSONDecoder().decode(FanControlResponse.self, from: data)
            if let error = response.error {
                cancelSlider()
                // A valid helper response is not a broken transport. Retain only
                // verified independent leases. A failed batch still rolls back.
                if kind == .control, let id = singleControl, let snapshot = response.status,
                   let fan = snapshot.fans.first(where: { $0.id == id }),
                   fan.mode == .automatic || fan.takeoverRPM != nil {
                    profiles[id] = nil
                    confirmed[id] = nil
                    planned.removeAll()
                    status = snapshot
                    ownsLease = (snapshot.leaseRemainingSeconds ?? 0) > 0
                    updateHeartbeat()
                    message = fan.name + " · " + error.message + (fan.mode == .automatic ? " 当前为系统自动。" : " 仍有手动目标。")
                } else {
                    closeConnection()
                    message = error.message
                }
                singleControl = nil
                return
            }
            if kind == .control {
                singleControl = nil
                if let id = sliderFan {
                    guard let applied = response.appliedTarget, applied.fanIndex == id else {
                        connectionLost()
                        return
                    }
                    if sliderTargets[id] == Int(applied.requestedRPM.rounded()) { sliderTargets[id] = nil }
                    sliderFan = nil
                }
            }
            guard let newStatus = response.status else { connectionLost(); return }
            if status == nil && connectionFailed { message = nil }
            connectionFailed = false
            status = newStatus
            ownsLease = (response.status?.leaseRemainingSeconds ?? 0) > 0
            if kind != .heartbeat {
                if let target = response.appliedTarget {
                    message = target.wasClamped ? String(format: "目标已按硬件范围调整为 %.0f rpm。", target.effectiveRPM)
                        : String(format: "目标已应用：%.0f rpm。", target.effectiveRPM)
                } else if kind == .control { message = nil }
            }
            if let target = response.appliedTarget { confirmed[target.fanIndex] = target.effectiveRPM }
            // A lost per-fan target must not invalidate the other fan's lease.
            // Never reapply a stale target over a new system or external decision.
            var released: [String] = []
            for (id, rpm) in confirmed {
                guard let fan = newStatus.fans.first(where: { $0.id == id }) else {
                    closeConnection()
                    message = "无法核实风扇状态，已停止接管。"
                    return
                }
                if fan.canControl, ownsLease, fan.mode == .manual,
                   let actual = fan.targetRPM, abs(actual - rpm) <= 1 { continue }
                guard fan.mode == .automatic || fan.takeoverRPM != nil else {
                    closeConnection()
                    message = "无法核实风扇控制权，已停止接管。"
                    return
                }
                profiles[id] = nil
                confirmed[id] = nil
                planned.removeAll { $0.0 == id }
                sliderTargets[id] = nil
                released.append(fan.name + (fan.mode == .automatic ? "已恢复系统自动" : "目标被外部更改"))
            }
            if !released.isEmpty { message = released.sorted().joined(separator: "，") + "。" }
            updateHeartbeat()
            if kind == .control { sendNext() }
            if !sliderTargets.isEmpty { pumpSlider() }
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
