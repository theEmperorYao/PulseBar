import XCTest
@testable import MonitorCore

final class LinkMetricsTests: XCTestCase {
    private func counts(_ down: UInt64, _ up: UInt64) -> LinkMetrics.Counters {
        .init(received: down, sent: up, packetsIn: 0, packetsOut: 0, errorsIn: 0, errorsOut: 0, mtu: 1500)
    }

    func testIndependentTunnelAndPhysicalCounters() {
        var delta = LinkDelta()
        let base = UInt64(UInt32.max)
        let first = delta.consume(["utun9": counts(15, 30), "en0": counts(base, 10)], at: 1)
        XCTAssertTrue(first.allSatisfy { $0.download == nil && $0.upload == nil })
        let next = delta.consume(["en0": counts(base + 20, 14), "utun9": counts(35, 32)], at: 3)
        XCTAssertEqual(next.map(\.id), ["en0", "utun9"])
        XCTAssertEqual(next.map(\.download), [10, 10])
        XCTAssertEqual(next.map(\.upload), [2, 1])
    }

    func testCounterResetAndReconnect() {
        var delta = LinkDelta()
        _ = delta.consume(["en0": counts(100, 100)], at: 1)
        let reset = delta.consume(["en0": counts(1, 100)], at: 2)
        XCTAssertNil(reset.first?.download)
        XCTAssertEqual(reset.first?.upload, 0)
        _ = delta.consume([:], at: 3)
        XCTAssertNil(delta.consume(["en0": counts(110, 110)], at: 4).first?.download)
        XCTAssertNil(delta.consume(["en0": counts(120, 120)], at: 4).first?.upload)
    }
}
