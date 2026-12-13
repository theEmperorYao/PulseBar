import XCTest
@testable import PulseBar

final class DeveloperDockerTests: XCTestCase {
    func testLocalOnlyAndFullIDs() {
        XCTAssertTrue(LocalDocker.allCases.allSatisfy { $0.socket.hasPrefix("/") && $0.socket.hasSuffix(".sock") })
        XCTAssertTrue(LocalDocker.validID(String(repeating: "f0", count: 32)))
        for input in ["--help", "abc", String(repeating: "x", count: 64)] {
            XCTAssertFalse(LocalDocker.validID(input))
        }
    }

    func testRowsAndStatistics() throws {
        let rows = try LocalDocker.lines(LocalDocker.Container.self, #"{"ID":"a","Names":"demo","Image":"redis","Ports":"","Status":"Up","State":"running","Project":"dev"}"#)
        XCTAssertEqual(rows.first?.group, "Compose · dev")
        XCTAssertEqual(rows.first?.actions, [.stop, .restart])
        let stats = try LocalDocker.lines(LocalDocker.Stats.self, #"{"ID":"a","CPUPerc":"130.02%","MemUsage":"233MiB / 2GiB","MemPerc":"11.38%","NetIO":"0B / 0B","BlockIO":"0B / 0B","PIDs":"3"}"#)
        XCTAssertEqual(stats.first?.memory, "233MiB")
        XCTAssertEqual(stats.first?.cpu, 130.02 / Double(ProcessInfo.processInfo.activeProcessorCount))
        XCTAssertNil(LocalDocker.Stats.percent("--"))
        XCTAssertNil(LocalDocker.Stats.percent("nan%"))
        XCTAssertThrowsError(try LocalDocker.lines(LocalDocker.Container.self, "{}"))
    }
}
