import XCTest
@testable import MonitorCore

final class GPUTests: XCTestCase {
    func testUnsupportedFieldsRemainNilRatherThanIdleZero() {
        let empty = GPUReading.empty
        XCTAssertNil(empty.utilization)
        XCTAssertNil(empty.rendererUtilization)
        XCTAssertNil(empty.tilerUtilization)
        XCTAssertNil(empty.deviceMemoryBytes)
        XCTAssertNil(empty.coreCount)
        let idle = GPUReading(deviceName: "Test", utilization: 0, rendererUtilization: 0,
                              tilerUtilization: 0, deviceMemoryBytes: 0, coreCount: 16)
        XCTAssertEqual(idle.utilization, 0)
        XCTAssertEqual(idle.deviceMemoryBytes, 0)
    }

    func testPercentagesAreFiniteClampedAndCoreCountCannotBeInvalid() {
        let reading = GPUReading(deviceName: "Test", utilization: 150, rendererUtilization: -10,
                                 tilerUtilization: .nan, deviceMemoryBytes: nil, coreCount: 0)
        XCTAssertEqual(reading.utilization, 100)
        XCTAssertEqual(reading.rendererUtilization, 0)
        XCTAssertNil(reading.tilerUtilization)
        XCTAssertNil(reading.coreCount)
        let invalid = GPUReading(deviceName: "Test", utilization: .infinity, rendererUtilization: -.infinity,
                                 tilerUtilization: nil, deviceMemoryBytes: nil, coreCount: nil)
        XCTAssertNil(invalid.utilization)
        XCTAssertNil(invalid.rendererUtilization)
    }

    func testReadingRoundTripsMissingAndValidFields() throws {
        let reading = GPUReading(deviceName: "Apple Test GPU", utilization: 31.5, rendererUtilization: nil,
                                 tilerUtilization: 22, deviceMemoryBytes: 1_234_567, coreCount: 16)
        let decoded = try JSONDecoder().decode(GPUReading.self, from: JSONEncoder().encode(reading))
        XCTAssertEqual(decoded.deviceName, "Apple Test GPU")
        XCTAssertEqual(decoded.utilization, 31.5)
        XCTAssertNil(decoded.rendererUtilization)
        XCTAssertEqual(decoded.deviceMemoryBytes, 1_234_567)
        XCTAssertEqual(decoded.coreCount, 16)
    }

    func testLiveRegistryReadingOnSupportedGPU() throws {
        let reading = GPUSampler().sample()
        guard let utilization = reading.utilization else {
            throw XCTSkip("This host does not expose IOAccelerator Device Utilization %")
        }
        XCTAssertFalse(reading.deviceName.isEmpty)
        XCTAssertTrue(utilization.isFinite && (0...100).contains(utilization))
        if let renderer = reading.rendererUtilization { XCTAssertTrue((0...100).contains(renderer)) }
        if let tiler = reading.tilerUtilization { XCTAssertTrue((0...100).contains(tiler)) }
        if let count = reading.coreCount { XCTAssertGreaterThan(count, 0) }
        print("LIVE_GPU_PROBE \(String(data: try JSONEncoder().encode(reading), encoding: .utf8)!)")
    }
}
