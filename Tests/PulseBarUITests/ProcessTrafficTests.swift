import XCTest
import MonitorCore
@testable import PulseBar

final class ProcessTrafficTests: XCTestCase {
    private func process(_ start: UInt64) -> ProcessReading {
        ProcessReading(identity: .init(pid: 23, startTime: start, uid: 501),
                       name: "Test", executablePath: "", cpuPercent: 0, residentBytes: 0,
                       canTerminate: false, restrictionReason: nil)
    }

    func testNettopFieldsAndMalformedInput() throws {
        let counts = try XCTUnwrap(ProcessTraffic.parse(",bytes_in,bytes_out,\nMy.app,Helper.23,4500000000,1500,\nzero.0,100,100,\nbad.5,x,1,\n"))
        XCTAssertEqual(counts.count, 1)
        XCTAssertEqual(counts[23]?.received, 4_500_000_000)
        XCTAssertEqual(counts[23]?.sent, 1500)
        XCTAssertNil(ProcessTraffic.parse(",bytes_out,bytes_in,\napp.23,5,6,"))
    }

    func testRatesResetAndPIDReuse() {
        var delta = ProcessTraffic()
        func sample(_ count: UInt64, at time: Double, start: UInt64 = 1) -> [ProcessTraffic.Row] {
            delta.consume([23: .init(received: count, sent: 99)], processes: [process(start)], at: time)
        }
        XCTAssertTrue(sample(100, at: 1).isEmpty)
        XCTAssertEqual(sample(300, at: 3).first?.download, 100)
        XCTAssertTrue(sample(400, at: 5, start: 2).isEmpty)
        XCTAssertTrue(sample(50, at: 7, start: 2).isEmpty)
        XCTAssertTrue(sample(50, at: 9, start: 2).isEmpty)
        XCTAssertTrue(sample(500, at: 11, start: 0).isEmpty)
    }

    func testLocalNettopProbe() async throws {
        guard ProcessInfo.processInfo.environment["PULSEBAR_TEST_NETTOP"] == "1" else {
            throw XCTSkip("Set PULSEBAR_TEST_NETTOP=1 for the local system probe.")
        }
        let counts = try await ProcessTraffic.sample()
        XCTAssertFalse(try XCTUnwrap(counts).isEmpty)
    }
}
