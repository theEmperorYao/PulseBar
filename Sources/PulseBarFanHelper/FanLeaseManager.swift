import Foundation
import FanControlIPC

/// Queue-confined, best-effort ownership: SMC has no exclusive per-controller lock.
final class FanLeaseManager {
    private struct Lease { let owner: UUID; let uid: UInt32; var expiry: Double }
    private let backend: FanHardwareBackend
    private let journal: FanLeaseJournal
    private let now: () -> Double
    private var leases: [Int: Lease] = [:]
    private var expected: [Int: FanExpectedState] = [:]
    private var recovery: Set<Int> = []

    init(backend: FanHardwareBackend, journal: FanLeaseJournal, now: @escaping () -> Double) throws {
        self.backend = backend; self.journal = journal; self.now = now
        expected = try journal.load()
        recovery = Set(expected.keys)
        if !recovery.isEmpty { try restore(recovery) }
    }

    func status(owner: UUID) throws -> FanControlStatus {
        let capabilities = try backend.capabilities()
        try relinquishChanged(capabilities)
        let fans = capabilities.map { fan -> FanControlCapability in
            let otherOwner = leases[fan.id].map { $0.owner != owner } ?? false
            let foreignManual = fan.mode == .manual && expected[fan.id] == nil
            let offer = foreignManual && fan.canControl && leases[fan.id] == nil && !recovery.contains(fan.id)
            let blocked = otherOwner || foreignManual || recovery.contains(fan.id)
            return FanControlCapability(id: fan.id, name: fan.name, currentRPM: fan.currentRPM,
                minimumRPM: fan.minimumRPM, maximumRPM: fan.maximumRPM, mode: fan.mode,
                targetRPM: fan.targetRPM, canControl: fan.canControl && !blocked,
                unavailableReason: otherOwner ? "该风扇正由另一个连接控制。" : foreignManual ? "检测到已有手动目标。请先停用其他调速工具，再确认接管。" : recovery.contains(fan.id) ? "正在恢复自动模式。" : fan.unavailableReason,
                takeoverRPM: offer ? fan.targetRPM : nil)
        }
        let remaining = leases.values.filter { $0.owner == owner }.map { max(0, $0.expiry - now()) }.min()
        return FanControlStatus(fans: fans, helperVersion: "0.2.4", leaseRemainingSeconds: remaining)
    }

    func setTarget(fan: Int, rpm: Double, owner: UUID, uid: UInt32, observedRPM: Double? = nil) throws -> FanAppliedTarget {
        let previouslyOwned = leases[fan]?.owner == owner
        guard let capability = try status(owner: owner).fans.first(where: { $0.id == fan }),
              !previouslyOwned || leases[fan]?.owner == owner else {
            throw FanControlFailure(code: "unavailable_fan", message: "该风扇当前不能由本连接控制。")
        }
        if let observedRPM {
            guard observedRPM.isFinite, observedRPM >= 0, observedRPM <= 30000,
                  capability.takeoverRPM == observedRPM, leases[fan] == nil,
                  expected[fan] == nil, !recovery.contains(fan) else {
                throw FanControlFailure(code: "changed", message: "原有转速或控制权已变化，请刷新后重试。")
            }
        } else if !capability.canControl {
            throw FanControlFailure(code: "blocked", message: "该风扇需要单独确认接管。")
        }
        let target = try FanTargetPolicy.validated(fanIndex: fan, requestedRPM: rpm,
            minimumRPM: capability.minimumRPM, maximumRPM: capability.maximumRPM)
        let transition = FanExpectedState(targetRPM: target.effectiveRPM, previousTargetRPM: capability.targetRPM)
        var proposed = expected; proposed[fan] = transition
        // Persist expected mode=manual and old/new targets before the two-step write.
        try journal.store(proposed)
        expected = proposed
        leases[fan] = Lease(owner: owner, uid: uid, expiry: now() + FanControlConfiguration.leaseSeconds)
        do {
            let applied = try backend.target(fan: fan, rpm: target.effectiveRPM)
            guard applied.isFinite, abs(applied - target.effectiveRPM) <= 1 else {
                throw FanControlFailure(code: "target_readback", message: "风扇目标读回与请求不一致。")
            }
            expected[fan] = FanExpectedState(targetRPM: applied)
            try journal.store(expected)
            return FanAppliedTarget(fanIndex: fan, requestedRPM: rpm, effectiveRPM: applied,
                                    wasClamped: target.wasClamped || applied != rpm)
        } catch {
            recovery.insert(fan)
            try? restore([fan])
            throw error
        }
    }

    func setAutomatic(fan: Int, owner: UUID) throws {
        if let lease = leases[fan] {
            guard lease.owner == owner else { throw FanControlFailure(code: "lease_owner", message: "只能恢复本连接接管的风扇。") }
            try restore([fan]); return
        }
        guard let capability = try backend.capabilities().first(where: { $0.id == fan }), capability.mode == .automatic else {
            throw FanControlFailure(code: "lease_owner", message: "该风扇不属于本连接，未修改其模式。")
        }
    }

    func heartbeat(owner: UUID) {
        let instant = now()
        // A late heartbeat cannot revive an already expired lease, even between timer ticks.
        for fan in Array(leases.keys) where leases[fan]?.owner == owner && !recovery.contains(fan) {
            if let expiry = leases[fan]?.expiry, expiry > instant {
                leases[fan]?.expiry = instant + FanControlConfiguration.leaseSeconds
            }
        }
    }

    func disconnect(owner: UUID) throws {
        let fans = Set(leases.filter { $0.value.owner == owner }.map(\.key))
        recovery.formUnion(fans); try restore(fans)
    }
    func expire(consoleUID: UInt32?) throws {
        let expired = Set(leases.filter { $0.value.expiry <= now() || $0.value.uid != consoleUID }.map(\.key))
        recovery.formUnion(expired); try restore(recovery)
    }
    func shutdown() throws { try restore(Set(expected.keys)) }

    private func relinquishChanged(_ capabilities: [FanControlCapability]) throws {
        var changed = false
        for fan in capabilities where expected[fan.id] != nil {
            // A confirmed automatic mode or different manual target means our claim is gone.
            let differs = fan.mode == .automatic || (fan.mode == .manual && fan.targetRPM.map { !expected[fan.id]!.matches($0) } == true)
            if differs { release(fan.id); changed = true }
        }
        if changed { try journal.store(expected) }
    }
    private func release(_ fan: Int) {
        leases.removeValue(forKey: fan); expected.removeValue(forKey: fan); recovery.remove(fan)
    }
    private func restore(_ fans: Set<Int>) throws {
        guard !fans.isEmpty else { return }
        var failure: Error?
        for index in fans.sorted() {
            guard let claim = expected[index] else { release(index); continue }
            do {
                guard let actual = try backend.capabilities().first(where: { $0.id == index }) else {
                    throw FanControlFailure(code: "missing_fan", message: "无法核实待恢复风扇状态。")
                }
                if actual.mode == .automatic { release(index); continue }
                guard actual.mode == .manual, let target = actual.targetRPM else {
                    throw FanControlFailure(code: "unknown_fan_state", message: "无法核实风扇模式，保留恢复记录。")
                }
                guard claim.matches(target) else {
                    // Another controller's confirmed target change: release, never overwrite it.
                    release(index); continue
                }
                try backend.automatic(fan: index)
                release(index)
            } catch { recovery.insert(index); failure = error }
        }
        try journal.store(expected)
        if let failure { throw failure }
    }
}
