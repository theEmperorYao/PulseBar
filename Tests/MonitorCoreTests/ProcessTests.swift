import XCTest
import Darwin
@testable import MonitorCore

final class ProcessTests: XCTestCase {
    func testSnapshotReusePreservesIdentityAndResetsEnergyBaseline() throws {
        let sampler = ProcessSampler()
        func own(_ detailed: Bool) throws -> ProcessReading {
            try XCTUnwrap(sampler.sample(detailed: detailed, reusePaths: true).first { $0.identity.pid == getpid() })
        }
        let first = try own(true)
        let cached = try own(false)
        XCTAssertTrue(cached.hasResourceAccess)
        XCTAssertFalse(cached.canTerminate)
        XCTAssertEqual(cached.identity, first.identity)
        XCTAssertEqual(cached.executablePath, first.executablePath)
        XCTAssertNil(cached.footprint)
        XCTAssertNil(try own(true).cpuWatts)
    }

    func testCPUPercentageUsesMachineCapacityAndHandlesResets() {
        XCTAssertEqual(ProcessSampler.cpuPercentage(current: 2_000_000_000, previous: 0,
                                                     now: 1_000_000_001, then: 1, coreCount: 8), 25, accuracy: 0.001)
        XCTAssertEqual(ProcessSampler.cpuPercentage(current: 3, previous: 4,
                                                     now: 10, then: 1, coreCount: 8), 0)
        XCTAssertEqual(ProcessSampler.cpuPercentage(current: 4, previous: 3,
                                                     now: 1, then: 1, coreCount: 8), 0)
        XCTAssertEqual(ProcessSampler.cpuPercentage(current: UInt64.max, previous: 0,
                                                     now: 2, then: 1, coreCount: 1), 100)
        XCTAssertEqual(ProcessSampler.cpuPercentage(current: 4, previous: 3,
                                                     now: 10, then: 1, coreCount: 0), 0)
    }

    func testSamplerProtectsItselfAndTracksWholeIdentity() throws {
        let sampler = ProcessSampler()
        let readings = sampler.sample()
        let own = try XCTUnwrap(readings.first { $0.identity.pid == getpid() })
        XCTAssertFalse(own.canTerminate)
        XCTAssertNotNil(own.restrictionReason)
        XCTAssertGreaterThan(own.identity.startTime, 0)
        XCTAssertEqual(own.identity.uid, geteuid())
        XCTAssertTrue(readings.allSatisfy { $0.cpuPercent == 0 })
        XCTAssertEqual(Set(readings.map(\.identity)).count, readings.count)
        let second = sampler.sample()
        XCTAssertTrue(second.allSatisfy { $0.cpuPercent.isFinite && (0...100).contains($0.cpuPercent) })
    }

    @MainActor
    func testEndsOnlyOurDisposableSubprocessWithSIGTERM() throws {
        let child = try makeFixture()
        defer { cleanUp(child) }
        let identity = try identity(of: child)
        try ProcessController().perform(.terminate, on: identity)
        try waitForFixtureExit(child)
        XCTAssertEqual(child.terminationReason, .uncaughtSignal)
        XCTAssertEqual(child.terminationStatus, SIGTERM)
    }

    @MainActor
    func testForceKillOfOurDisposableSubprocess() throws {
        let child = try makeFixture()
        defer { cleanUp(child) }
        let identity = try identity(of: child)
        try ProcessController().perform(.forceKill, on: identity)
        try waitForFixtureExit(child)
        XCTAssertEqual(child.terminationReason, .uncaughtSignal)
        XCTAssertEqual(child.terminationStatus, SIGKILL)
    }

    @MainActor
    func testStaleIdentityDoesNotSignalFixture() throws {
        let child = try makeFixture()
        defer { cleanUp(child) }
        let correct = try identity(of: child)
        let stale = ProcessIdentity(pid: correct.pid, startTime: correct.startTime + 1, uid: correct.uid)
        XCTAssertThrowsError(try ProcessController().perform(.forceKill, on: stale)) { error in
            XCTAssertEqual(error as? ProcessControlError, .identityChanged)
        }
        XCTAssertTrue(child.isRunning)
        let wrongOwner = ProcessIdentity(pid: correct.pid, startTime: correct.startTime, uid: correct.uid + 1)
        XCTAssertThrowsError(try ProcessController().perform(.terminate, on: wrongOwner)) { error in
            XCTAssertEqual(error as? ProcessControlError, .identityChanged)
        }
        XCTAssertTrue(child.isRunning)
    }

    @MainActor
    func testNormalQuitDoesNotEscalateForACommandLineFixture() throws {
        let child = try makeFixture()
        defer { cleanUp(child) }
        let identity = try identity(of: child)
        XCTAssertThrowsError(try ProcessController().perform(.quit, on: identity)) { error in
            XCTAssertEqual(error as? ProcessControlError, .normalQuitUnavailable)
        }
        XCTAssertTrue(child.isRunning)
    }

    private func makeFixture() throws -> Process {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        return child
    }

    private func identity(of child: Process) throws -> ProcessIdentity {
        let reading = try XCTUnwrap(ProcessSampler().sample().first { $0.identity.pid == child.processIdentifier })
        XCTAssertTrue(reading.canTerminate, reading.restrictionReason ?? "")
        return reading.identity
    }

    private func waitForFixtureExit(_ child: Process) throws {
        let deadline = Date().addingTimeInterval(3)
        while child.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertFalse(child.isRunning, "Disposable subprocess did not exit within three seconds")
        guard !child.isRunning else { throw FixtureTimeout() }
        child.waitUntilExit()
    }

    private func cleanUp(_ child: Process) {
        // This Process instance was created by this test; never looks up or touches an existing app.
        guard child.isRunning else { return }
        child.terminate()
        let deadline = Date().addingTimeInterval(2)
        while child.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        if child.isRunning { _ = Darwin.kill(child.processIdentifier, SIGKILL) }
        child.waitUntilExit()
    }

    private struct FixtureTimeout: Error {}
}
