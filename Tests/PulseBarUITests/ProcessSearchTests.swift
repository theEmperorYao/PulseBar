import XCTest
import Darwin
import MonitorCore
@testable import PulseBar

final class ProcessSearchTests: XCTestCase {
    func testQueriesAndAppGroups() throws {
        XCTAssertEqual(ProcessSearch(" APP:Google Chrome "), .application("Google Chrome"))
        XCTAssertEqual(ProcessSearch("port:8080"), .port(8080))
        XCTAssertEqual(ProcessSearch("port:0"), .invalidPort)
        XCTAssertEqual(ProcessSearch("port:65536"), .invalidPort)
        XCTAssertEqual(ProcessSearch("port:80x"), .invalidPort)
        XCTAssertEqual(ProcessSearch("8080"), .text)

        func process(_ pid: Int32, _ path: String, uid: UInt32 = 501) -> ProcessReading {
            ProcessReading(identity: .init(pid: pid, startTime: 1, uid: uid),
                           name: "Worker", executablePath: path, cpuPercent: 10, residentBytes: 300,
                           canTerminate: false, restrictionReason: nil)
        }
        let path = "/Applications/Google Chrome.app/Contents/"
        let list = [
            process(1, path + "MacOS/Chrome"), process(2, path + "Frameworks/Helper.app/Contents/MacOS/Worker"),
            process(3, path + "MacOS/Chrome", uid: 502), process(4, "/usr/bin/worker")
        ]
        let groups = ApplicationSummary.summarize(list, byMemory: false)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups.first?.id.name, "Google Chrome")
        XCTAssertEqual(groups.first?.cpu, 20)
        XCTAssertEqual(groups.first?.rss, 600)
    }

    func testCurrentProcessOwnsLocalTCPAndUDPOnlyForMatchingIdentity() async throws {
        for kind in [SOCK_STREAM, SOCK_DGRAM] {
            let fd = socket(AF_INET, kind, 0)
            XCTAssertGreaterThanOrEqual(fd, 0)
            defer { close(fd) }
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            var size = socklen_t(addr.sin_len)
            try withUnsafeMutablePointer(to: &addr) { pointer in
                try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    guard Darwin.bind(fd, $0, size) == 0, getsockname(fd, $0, &size) == 0 else { throw POSIXError(.EADDRNOTAVAIL) }
                }
            }
            if kind == SOCK_STREAM { XCTAssertEqual(listen(fd, 1), 0) }
            let me = try XCTUnwrap(ProcessSampler().sample().first { $0.id.pid == getpid() })
            let fake = ProcessReading(identity: .init(pid: getpid(), startTime: me.id.startTime + 1, uid: getuid()),
                name: "Fake", executablePath: "", cpuPercent: 0, residentBytes: 0,
                canTerminate: false, restrictionReason: nil)
            let hits = try await ProcessSearch.owners(of: UInt16(bigEndian: addr.sin_port), among: [me, fake])
            XCTAssertEqual(hits, [me.identity])
        }
    }
}
