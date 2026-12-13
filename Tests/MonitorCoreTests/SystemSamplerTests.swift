import XCTest
@testable import MonitorCore

final class SystemSamplerTests: XCTestCase {
    func testWakeClearsRatesAndRetainsSessionTotals() {
        let sampler = SystemSampler()
        _ = sampler.sample()
        let before = sampler.sample(interfaces: false)
        sampler.resetDeltas()
        let after = sampler.sample()
        XCTAssertEqual(after.network.downloadBytesPerSecond, 0)
        XCTAssertEqual(after.network.uploadBytesPerSecond, 0)
        XCTAssertEqual(after.network.receivedBytes, before.network.receivedBytes)
        XCTAssertTrue(after.storage.drives.allSatisfy { $0.rates == nil })
        XCTAssertTrue(after.links.interfaces.allSatisfy { $0.download == nil && $0.upload == nil })
    }

    private func ticks(_ user: UInt32, _ system: UInt32, _ idle: UInt32, _ nice: UInt32 = 0) -> CPUTickCounter {
        CPUTickCounter(user: user, system: system, idle: idle, nice: nice)
    }

    func testCPUFirstSampleIsBaselineAndIncludesEveryLogicalCore() {
        var delta = CPUCounterDelta()
        let first = delta.consume([ticks(20, 10, 70), ticks(100, 50, 40)])
        XCTAssertEqual(first.usage, 0)
        XCTAssertEqual(first.cores, [0, 0])
    }

    func testCPUComputesPerCoreAndWeightedAggregateFromDeltas() {
        var delta = CPUCounterDelta()
        _ = delta.consume([ticks(0, 0, 0), ticks(0, 0, 0)])
        let next = delta.consume([ticks(20, 10, 70), ticks(20, 20, 160)])
        XCTAssertEqual(next.cores[0], 30, accuracy: 0.0001)
        XCTAssertEqual(next.cores[1], 20, accuracy: 0.0001)
        // Aggregate weights ticks rather than averaging unrelated cumulative counters.
        XCTAssertEqual(next.usage, 70.0 / 300 * 100, accuracy: 0.0001)
        XCTAssertEqual(next.user + next.system, next.usage, accuracy: 0.0001)
    }

    func testCPUCounterWrapIsHandledWithoutOverflow() {
        var delta = CPUCounterDelta()
        _ = delta.consume([ticks(.max - 2, 10, 20)])
        let next = delta.consume([ticks(2, 15, 30)])
        XCTAssertEqual(next.usage, 50, accuracy: 0.0001) // user delta5 + system5 /20
        XCTAssertEqual(next.user, 25, accuracy: 0.0001)
        XCTAssertEqual(next.system, 25, accuracy: 0.0001)
    }

    func testCPUZeroElapsedTicksAndCoreCountChangesAreBaselined() {
        var delta = CPUCounterDelta()
        let old = [ticks(1, 2, 3)]
        _ = delta.consume(old)
        XCTAssertEqual(delta.consume(old).cores, [0])
        let changed = delta.consume([ticks(4, 5, 6), ticks(4, 5, 6)])
        XCTAssertEqual(changed.usage, 0)
        XCTAssertEqual(changed.cores, [0, 0])
    }

    private func network(_ received: UInt64, _ sent: UInt64, interface: String = "en0") -> NetworkCounterSample {
        NetworkCounterSample(interface: interface, address: "192.0.2.4", received: received, sent: sent)
    }

    func testNetworkFirstSampleDoesNotIncludeTrafficBeforeAppLaunch() {
        var delta = NetworkCounterDelta()
        let first = delta.consume(network(9_000_000_000, 5_000_000_000), at: 100)
        XCTAssertEqual(first.downloadBytesPerSecond, 0)
        XCTAssertEqual(first.receivedBytes, 0)
        XCTAssertEqual(first.sentBytes, 0)
    }

    func testNetworkUsesMonotonicElapsedTimeAnd64BitCounters() {
        var delta = NetworkCounterDelta()
        _ = delta.consume(network(5_000_000_000, 9_000_000_000), at: 100)
        let next = delta.consume(network(5_000_004_000, 9_000_002_000), at: 102)
        XCTAssertEqual(next.downloadBytesPerSecond, 2_000)
        XCTAssertEqual(next.uploadBytesPerSecond, 1_000)
        XCTAssertEqual(next.receivedBytes, 4_000)
        XCTAssertEqual(next.sentBytes, 2_000)
    }

    func testNetworkInterfaceSwitchAndCounterResetCannotCreateSpikes() {
        var delta = NetworkCounterDelta()
        _ = delta.consume(network(1_000, 2_000), at: 1)
        _ = delta.consume(network(1_500, 2_500), at: 2)
        let switched = delta.consume(network(10_000_000, 100, interface: "en7"), at: 3)
        XCTAssertEqual(switched.downloadBytesPerSecond, 0)
        XCTAssertEqual(switched.receivedBytes, 500)
        let reset = delta.consume(network(20, 200, interface: "en7"), at: 4)
        XCTAssertEqual(reset.downloadBytesPerSecond, 0)
        XCTAssertEqual(reset.uploadBytesPerSecond, 100)
        XCTAssertEqual(reset.receivedBytes, 500)
        XCTAssertEqual(reset.sentBytes, 600)
    }

    func testNetworkDisconnectAndInvalidClockCannotProduceNonfiniteRates() {
        var delta = NetworkCounterDelta()
        _ = delta.consume(network(100, 100), at: 1)
        let stopped = delta.consume(network(200, 200), at: 1)
        XCTAssertEqual(stopped.downloadBytesPerSecond, 0)
        _ = delta.consume(nil, at: 2)
        let restored = delta.consume(network(90_000, 90_000), at: 3)
        XCTAssertEqual(restored.downloadBytesPerSecond, 0)
        XCTAssertEqual(restored.receivedBytes, 0)
        let invalid = delta.consume(network(90_100, 90_100), at: .nan)
        XCTAssertEqual(invalid.downloadBytesPerSecond, 0)
        XCTAssertTrue(invalid.downloadBytesPerSecond.isFinite)
    }

    func testNetworkTinyClockIntervalNeverLeaksInfinity() {
        var delta = NetworkCounterDelta()
        _ = delta.consume(network(0, 0), at: 0)
        let tiny = delta.consume(network(.max, .max), at: .leastNonzeroMagnitude)
        XCTAssertTrue(tiny.downloadBytesPerSecond.isFinite)
        XCTAssertTrue(tiny.uploadBytesPerSecond.isFinite)
    }

    func testLiveSamplerReturnsPhysicalHostDataAndCodableSnapshot() throws {
        let sampler = SystemSampler()
        let snapshot = sampler.sample()
        XCTAssertEqual(snapshot.cpu.cores.count, ProcessInfo.processInfo.processorCount)
        XCTAssertTrue(snapshot.cpu.cores.allSatisfy { $0.usage == 0 && $0.kind == .unknown })
        XCTAssertEqual(snapshot.cpu.usage, 0)
        XCTAssertEqual(snapshot.memory.total, ProcessInfo.processInfo.physicalMemory)
        XCTAssertLessThanOrEqual(snapshot.memory.used, snapshot.memory.total)
        XCTAssertGreaterThan(snapshot.disk.total, 0)
        XCTAssertLessThanOrEqual(snapshot.disk.available, snapshot.disk.total)
        XCTAssertEqual(snapshot.network.receivedBytes, 0)
        XCTAssertEqual(snapshot.network.downloadBytesPerSecond, 0)
        if let battery = snapshot.battery { XCTAssertTrue((0...100).contains(battery.percent)) }
        let data = try JSONEncoder().encode(snapshot)
        let copy = try JSONDecoder().decode(SystemSnapshot.self, from: data)
        XCTAssertEqual(copy.cpu.cores.count, snapshot.cpu.cores.count)
        XCTAssertEqual(copy.memory.total, snapshot.memory.total)
    }
}

final class SensorDecoderTests: XCTestCase {
    func testSMCFloatingPointAndStoppedFanZeroAreValid() {
        XCTAssertEqual(SMCNumberDecoder.decode(type: "flt ", bytes: [0, 0, 0, 0]), 0)
        XCTAssertEqual(SMCNumberDecoder.decode(type: "flt ", bytes: [0, 0, 0x6C, 0x42]), 59)
        XCTAssertEqual(SMCNumberDecoder.decode(type: "flt ", bytes: [0, 0, 0x80, 0x7F]), nil)
        XCTAssertEqual(SMCNumberDecoder.decode(type: "flt ", bytes: [0, 0, 0xC0, 0x7F]), nil)
    }

    func testSMCUnsignedIntegerByteOrder() {
        XCTAssertEqual(SMCNumberDecoder.decode(type: "ui8 ", bytes: [2]), 2)
        XCTAssertEqual(SMCNumberDecoder.decode(type: "ui16", bytes: [0x12, 0x34]), 0x1234)
        XCTAssertEqual(SMCNumberDecoder.decode(type: "ui32", bytes: [0x12, 0x34, 0x56, 0x78]), 0x12345678)
    }

    func testSMCSignedTemperatureAndFractionalFanValues() {
        XCTAssertEqual(SMCNumberDecoder.decode(type: "sp78", bytes: [0xFF, 0x80]), -0.5)
        XCTAssertEqual(SMCNumberDecoder.decode(type: "sp78", bytes: [0x3A, 0x80]), 58.5)
        XCTAssertEqual(SMCNumberDecoder.decode(type: "fpe2", bytes: [0x13, 0x62]), 1240.5)
        XCTAssertEqual(SMCNumberDecoder.decode(type: "si16", bytes: [0xFF, 0xFE]), -2)
    }

    func testSMCRejectsShortOrUnsupportedPayloads() {
        XCTAssertNil(SMCNumberDecoder.decode(type: "flt ", bytes: [1, 2, 3]))
        XCTAssertNil(SMCNumberDecoder.decode(type: "ui32", bytes: []))
        XCTAssertNil(SMCNumberDecoder.decode(type: "ioft", bytes: [0, 0, 0, 0]))
        XCTAssertNil(SMCNumberDecoder.decode(type: "bad", bytes: [0, 0]))
        XCTAssertNil(SMCNumberDecoder.decode(type: "spg8", bytes: [0, 0]))
        XCTAssertNil(SMCNumberDecoder.decode(type: "sp88", bytes: [0, 0])) // 17 bits including sign
        XCTAssertNil(SMCNumberDecoder.decode(type: "fp78", bytes: [0, 0])) // malformed unsigned width
    }

    func testLiveReadOnlySensorSamplerAndAverage() throws {
        let reading = SensorSampler().sample()
        guard !reading.temperatures.isEmpty || !reading.fans.isEmpty else {
            throw XCTSkip("This host exposes no supported read-only AppleSMC sensors: \(reading.status)")
        }
        XCTAssertEqual(reading.source, "AppleSMC")
        XCTAssertEqual(reading.status, "正常")
        XCTAssertTrue(reading.temperatures.allSatisfy { $0.value.isFinite && $0.value > 0 && $0.value < 150 })
        XCTAssertTrue(reading.fans.allSatisfy { $0.value.isFinite && $0.value >= 0 && $0.value < 30_000 })
        let cpu = reading.temperatures.filter { $0.category == "CPU" }.map(\.value)
        if !cpu.isEmpty {
            XCTAssertEqual(try XCTUnwrap(reading.cpuTemperature), cpu.reduce(0, +) / Double(cpu.count), accuracy: 0.00001)
        }
        let encoded = try JSONEncoder().encode(reading)
        let decoded = try JSONDecoder().decode(SensorReading.self, from: encoded)
        XCTAssertEqual(decoded.temperatures.count, reading.temperatures.count)
        print("LIVE_SENSOR_PROBE \(String(data: encoded, encoding: .utf8)!)")
    }
}
