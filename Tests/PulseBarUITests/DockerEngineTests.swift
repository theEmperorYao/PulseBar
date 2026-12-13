import XCTest
@testable import PulseBar

final class DockerEngineTests: XCTestCase {
    func testDeltasAndMissingCounters() throws {
        func reading(_ total: Int, _ system: Int) throws -> DockerEngine.Sample {
            let json = """
            {"id":"abc","cpu_stats":{"cpu_usage":{"total_usage":\(total)},"system_cpu_usage":\(system),"online_cpus":4},
             "memory_stats":{"usage":3145728,"limit":4194304,"stats":{"inactive_file":1048576}},
             "networks":{"en0":{"rx_bytes":50,"tx_bytes":15},"en1":{"rx_bytes":10,"tx_bytes":3}}}
            """
            return try JSONDecoder().decode(DockerEngine.Sample.self, from: Data(json.utf8))
        }
        let old = try reading(50, 100)
        let new = try reading(75, 300)
        XCTAssertNil(old.stats(since: nil).cpu)
        XCTAssertNil(old.stats(since: new.cpu_stats).cpu)
        XCTAssertNil(new.stats(since: new.cpu_stats).cpu)
        let stats = new.stats(since: old.cpu_stats)
        XCTAssertEqual(stats.CPUPerc, "50.00%")
        XCTAssertEqual(stats.memory, "2.0MiB")
        XCTAssertEqual(stats.MemPerc, "50.00%")
        XCTAssertEqual(stats.NetIO, "60B / 18B")
        XCTAssertEqual(stats.PIDs, "—")
    }

    func testEngineMetadata() throws {
        let json = """
        {"Id":"\(String(repeating: "a", count: 64))","Names":["/demo"],"Image":"redis","State":"running","Status":"Up",
        "Ports":[{"IP":"::1","PrivatePort":80,"PublicPort":8080,"Type":"tcp"}],"Labels":{"com.docker.compose.project":"test"}}
        """
        let row = try JSONDecoder().decode(DockerEngine.Summary.self, from: Data(json.utf8)).item()
        XCTAssertEqual(row.Names, "demo")
        XCTAssertEqual(row.Ports, "[::1]:8080→80/tcp")
        XCTAssertEqual(row.Project, "test")
    }

    func testRealLocalEngine() async throws {
        guard ProcessInfo.processInfo.environment["PB_TEST_DOCKER"] == "1" else { return }
        let client = DockerEngine(.preferred)
        let rows = try await client.list()
        let first = try await client.samples(rows)
        try await Task.sleep(for: .seconds(2))
        let second = try await client.samples(rows)
        let fallback = await client.fallback
        XCTAssertFalse(fallback)
        XCTAssertEqual(second.count, rows.filter(\.running).count)
        XCTAssertTrue(first.values.allSatisfy { $0.cpu == nil })
        XCTAssertTrue(second.values.allSatisfy { $0.cpu != nil && $0.memory != "—" })
        print("Docker API containers", rows.count, "stats", second.count, "fallback", fallback)
    }
}
