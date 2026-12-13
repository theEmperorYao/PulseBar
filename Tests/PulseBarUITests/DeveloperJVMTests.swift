import XCTest
@testable import PulseBar

final class DeveloperJVMTests: XCTestCase {
    func testPerfDataRequiresAccessibleV2AndBounds() throws {
        var blob: [UInt8] = [0xca, 0xfe, 0xc0, 0xc0, 1, 2, 0, 1] + Array(repeating: 0, count: 24)
        func word(_ value: Int, at start: Int) {
            for i in 0..<4 { blob[start + i] = UInt8(truncatingIfNeeded: value >> (i * 8)) }
        }
        var entries = 0
        func entry(_ key: String, number: UInt64 = 0, string: String? = nil) {
            let start = blob.count
            blob += Array(repeating: 0, count: 20)
            blob += Array(key.utf8) + [0]
            word(blob.count - start, at: start + 16)
            if let string {
                blob[start + 12] = 66
                word(string.utf8.count + 1, at: start + 8)
                blob += Array(string.utf8) + [0]
            } else {
                blob[start + 12] = 74
                blob += withUnsafeBytes(of: number.littleEndian) { Array($0) }
            }
            word(blob.count - start, at: start)
            word(20, at: start + 4)
            entries += 1
        }
        entry("java.property.java.version", string: "25.0.2")
        entry("sun.gc.policy.name", string: "GarbageFirst")
        entry("sun.gc.policy.generations", number: 1)
        entry("sun.gc.generation.0.spaces", number: 1)
        entry("sun.gc.generation.0.space.0.used", number: 1024)
        entry("sun.gc.generation.0.capacity", number: 2048)
        entry("sun.gc.collector.1.time", number: 500)
        entry("sun.os.hrt.frequency", number: 1000)
        word(blob.count, at: 8)
        word(32, at: 24)
        word(entries, at: 28)
        let result = try XCTUnwrap(JVMReading.decode(blob))
        XCTAssertEqual(result.heapRatio, 0.5)
        XCTAssertEqual(result.fullSeconds, 0.5)
        XCTAssertNil(result.threads)
        XCTAssertNil(JVMReading.decode(Array(blob.dropLast())))
        blob[7] = 0
        XCTAssertNil(JVMReading.decode(blob))
        blob[7] = 1
        word(Int(UInt32.max), at: 32)
        XCTAssertNil(JVMReading.decode(blob))
    }

    func testGCAndSustainedHeapAlerts() {
        var watch = JVMWatch()
        let start = Date()
        for i in 0..<20 {
            let alerts = watch.alerts(ratio: 0.91, full: UInt64(min(i, 3)), now: start.addingTimeInterval(Double(i * 3)))
            XCTAssertEqual(alerts.count, i == 3 ? 1 : 0)
        }
        XCTAssertEqual(watch.alerts(ratio: 0.91, full: 3, now: start.addingTimeInterval(60)).count, 1)
        XCTAssertTrue(watch.alerts(ratio: 0.91, full: 9, now: start.addingTimeInterval(123)).isEmpty)
    }
}
