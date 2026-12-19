import Foundation
import FanControlBridge
import FanControlIPC

/// In-memory tests only. Never constructs SMC/root journal/service/client.
enum FanHelperSelfTests {
    private enum Failed: Error { case assertion(String) }
    private static func check(_ condition: @autoclosure () -> Bool, _ name: String) throws {
        if !condition() { throw Failed.assertion(name) }
    }
    private final class Hardware: FanHardwareBackend {
        var modes: [Int: FanOperatingMode] = [0: .automatic, 1: .automatic]
        var actualTargets: [Int: Double] = [0: 1500, 1: 1500]
        var targets: [(Int, Double)] = []
        var automaticWrites: [Int] = []
        var failTarget = false
        func capabilities() throws -> [FanControlCapability] {
            (0...1).map { FanControlCapability(id: $0, name: "Mock \($0)", currentRPM: 0,
                minimumRPM: 1499, maximumRPM: $0 == 0 ? 4296 : 4744, mode: modes[$0]!,
                targetRPM: actualTargets[$0], canControl: true, unavailableReason: nil) }
        }
        func automatic(fan: Int) throws { automaticWrites.append(fan); modes[fan] = .automatic }
        func target(fan: Int, rpm: Double) throws -> Double {
            modes[fan] = .manual
            if failTarget { throw FanControlFailure(code: "mock", message: "injected failure") }
            actualTargets[fan] = rpm; targets.append((fan, rpm)); return rpm
        }
    }
    private final class Journal: FanLeaseJournal {
        var fans: [Int: FanExpectedState] = [:]
        var failStore = false
        func load() throws -> [Int: FanExpectedState] { fans }
        func store(_ fans: [Int: FanExpectedState]) throws {
            if failStore { throw Failed.assertion("mock disk failure") }
            self.fans = fans
        }
    }
    static func run() throws {
        var count = 0
        for (raw, expected) in [(0.0, 0), (3, 0), (1, 1), (2, -1), (255, -1), (Double.nan, -1)] {
            try check(pb_fc_normalize_mode(raw) == Int32(expected), "mode mapping: \(raw)")
            count += 1
        }
        for rpm in [0, -1, Double.nan, Double.infinity] {
            do { _ = try FanTargetPolicy.validated(fanIndex: 0, requestedRPM: rpm, minimumRPM: 1499, maximumRPM: 4296)
                throw Failed.assertion("invalid target accepted") }
            catch is FanControlFailure { count += 1 }
        }
        let low = try FanTargetPolicy.validated(fanIndex: 0, requestedRPM: 1, minimumRPM: 1499, maximumRPM: 4296)
        try check(low.effectiveRPM == 1499 && low.wasClamped, "minimum clamp"); count += 1
        let high = try FanTargetPolicy.validated(fanIndex: 1, requestedRPM: 99999, minimumRPM: 1499, maximumRPM: 4744)
        try check(high.effectiveRPM == 4744 && high.wasClamped, "maximum clamp"); count += 1
        let owner = UUID(), other = UUID()
        let hardware = Hardware(), journal = Journal()
        var clock = 0.0
        let manager = try FanLeaseManager(backend: hardware, journal: journal, now: { clock })
        _ = try manager.status(owner: owner)
        try check(hardware.automaticWrites.isEmpty && hardware.targets.isEmpty, "startup read-only"); count += 1
        _ = try manager.setTarget(fan: 0, rpm: 2000, owner: owner, uid: 501)
        try check(journal.fans[0]?.targetRPM == 2000 && hardware.targets.count == 1, "expected target persisted"); count += 1
        do { try manager.setAutomatic(fan: 0, owner: other); throw Failed.assertion("foreign owner") }
        catch is FanControlFailure { count += 1 }
        clock = 7; manager.heartbeat(owner: owner)
        clock = 9; try manager.expire(consoleUID: 501)
        try check(hardware.automaticWrites.isEmpty, "heartbeat renewed"); count += 1
        clock = 16; try manager.expire(consoleUID: 501)
        try check(hardware.automaticWrites == [0] && journal.fans.isEmpty, "expiry restore"); count += 1
        _ = try manager.setTarget(fan: 1, rpm: 2400, owner: owner, uid: 501)
        try manager.disconnect(owner: owner)
        try check(hardware.automaticWrites == [0, 1] && journal.fans.isEmpty, "disconnect restore"); count += 1
        hardware.modes[0] = .manual
        do { _ = try manager.setTarget(fan: 0, rpm: 2200, owner: owner, uid: 501); throw Failed.assertion("foreign manual takeover") }
        catch is FanControlFailure { count += 1 }
        hardware.modes[0] = .automatic
        journal.failStore = true
        let before = hardware.targets.count
        do { _ = try manager.setTarget(fan: 0, rpm: 2200, owner: owner, uid: 501); throw Failed.assertion("journal ignored") }
        catch { try check(hardware.targets.count == before, "no write on journal failure"); count += 1 }
        journal.failStore = false; hardware.failTarget = true
        do { _ = try manager.setTarget(fan: 0, rpm: 2200, owner: owner, uid: 501); throw Failed.assertion("backend ignored") }
        catch is FanControlFailure { try check(hardware.modes[0] == .automatic && journal.fans.isEmpty, "failure restored"); count += 1 }
        hardware.failTarget = false

        let lateHardware = Hardware(), lateJournal = Journal()
        var lateClock = 0.0
        let late = try FanLeaseManager(backend: lateHardware, journal: lateJournal, now: { lateClock })
        _ = try late.setTarget(fan: 0, rpm: 2000, owner: owner, uid: 501)
        lateClock = 9
        late.heartbeat(owner: owner)
        try late.expire(consoleUID: 501)
        try check(lateHardware.automaticWrites == [0] && lateJournal.fans.isEmpty, "late heartbeat cannot revive eight-second lease"); count += 1

        _ = try manager.setTarget(fan: 0, rpm: 2000, owner: owner, uid: 501)
        let writesBeforeChange = hardware.automaticWrites.count
        hardware.actualTargets[0] = 3100 // confirmed external controller changed target
        try manager.disconnect(owner: owner)
        try check(hardware.automaticWrites.count == writesBeforeChange && journal.fans.isEmpty,
                  "external target not overwritten on disconnect"); count += 1

        let recovering = Journal(); recovering.fans = [1: FanExpectedState(targetRPM: 2400)]
        let recoveredHardware = Hardware(); recoveredHardware.modes[1] = .manual; recoveredHardware.actualTargets[1] = 2400
        _ = try FanLeaseManager(backend: recoveredHardware, journal: recovering, now: { 0 })
        try check(recoveredHardware.automaticWrites == [1], "matching recorded lease recovery"); count += 1
        let foreignJournal = Journal(); foreignJournal.fans = [0: FanExpectedState(targetRPM: 2400)]
        let foreignHardware = Hardware(); foreignHardware.modes[0] = .manual; foreignHardware.actualTargets[0] = 3300
        _ = try FanLeaseManager(backend: foreignHardware, journal: foreignJournal, now: { 0 })
        try check(foreignHardware.automaticWrites.isEmpty && foreignJournal.fans.isEmpty, "restart releases changed external target"); count += 1

        let transitionJournal = Journal(); transitionJournal.fans = [0: FanExpectedState(targetRPM: 2200, previousTargetRPM: 1500)]
        let transitionHardware = Hardware(); transitionHardware.modes[0] = .manual
        _ = try FanLeaseManager(backend: transitionHardware, journal: transitionJournal, now: { 0 })
        try check(transitionHardware.automaticWrites == [0], "crash between mode and target recovers matching transition"); count += 1
        let switchedHardware = Hardware(), switchedJournal = Journal()
        let switched = try FanLeaseManager(backend: switchedHardware, journal: switchedJournal, now: { 0 })
        _ = try switched.setTarget(fan: 1, rpm: 2400, owner: owner, uid: 501)
        try switched.expire(consoleUID: 502)
        try check(switchedHardware.automaticWrites == [1], "console-user switch restores matching lease"); count += 1

        let external = Hardware()
        let controlled = try FanLeaseManager(backend: external, journal: Journal(), now: { 0 })
        _ = try controlled.setTarget(fan: 0, rpm: 2100, owner: owner, uid: 501)
        external.modes[0] = .automatic
        do {
            _ = try controlled.setTarget(fan: 0, rpm: 2300, owner: owner, uid: 501)
            throw Failed.assertion("reacquired automatic mode on curve update")
        } catch is FanControlFailure { count += 1 }
        try check(external.targets.count == 1, "external release respected"); count += 1

        let preexisting = Hardware()
        preexisting.modes = [0: .manual, 1: .manual]
        let takeover = try FanLeaseManager(backend: preexisting, journal: Journal(), now: { 0 })
        let offer = try takeover.status(owner: owner)
        try check(offer.fans[0].takeoverRPM == 1500 && !offer.fans[0].canControl, "manual needs confirmation"); count += 1
        preexisting.actualTargets[0] = 1522
        do {
            _ = try takeover.setTarget(fan: 0, rpm: 2321, owner: owner, uid: 501, observedRPM: 1500)
            throw Failed.assertion("stale confirmation accepted")
        } catch is FanControlFailure { count += 1 }
        _ = try takeover.setTarget(fan: 0, rpm: 2321, owner: owner, uid: 501, observedRPM: 1522)
        do {
            _ = try takeover.setTarget(fan: 0, rpm: 2500, owner: other, uid: 501, observedRPM: 2321)
            throw Failed.assertion("another session stole lease")
        } catch is FanControlFailure { count += 1 }
        try takeover.disconnect(owner: owner)
        try check(preexisting.targets.count == 1 && preexisting.automaticWrites == [0] && preexisting.modes[1] == .manual, "isolated takeover and release"); count += 1

        var order = FanReplyOrderingGate()
        let oldStatus = order.issue(control: false)
        let control = order.issue(control: true)
        try check(!order.accept(oldStatus), "pre-control status ignored"); count += 1
        try check(order.accept(control), "current control accepted"); count += 1
        let heartbeat = order.issue(control: false)
        order.invalidate()
        try check(!order.accept(heartbeat), "reply after disconnect ignored"); count += 1
        let older = order.issue(control: false), newer = order.issue(control: false)
        try check(order.accept(newer) && !order.accept(older), "out-of-order reply ignored"); count += 1
        let oldHeartbeat = order.issue(control: false)
        _ = order.issue(control: true)
        try check(!order.accept(oldHeartbeat), "pre-control heartbeat ignored"); count += 1
        print("Fan helper mock self-tests: \(count) passed; no hardware writes, registration, or root file access.")
    }
}
