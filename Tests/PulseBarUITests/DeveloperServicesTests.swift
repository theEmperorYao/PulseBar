import XCTest
import Darwin
import MonitorCore
@testable import PulseBar

final class DeveloperServicesTests: XCTestCase {
    func testOnlyCurrentOwnerListenersAndUDPBindingsAreShown() async throws {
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
            let port = UInt16(bigEndian: addr.sin_port)
            let result = try await DeveloperServices.scan([me, fake], portsOnly: true)
            XCTAssertEqual(result.map(\.id), [me.id])
            let endpoint = try XCTUnwrap(result.first?.bindings.first { $0.port == port })
            if kind == SOCK_STREAM {
                XCTAssertEqual(endpoint.key, "TCP:\(port)")
                XCTAssertEqual(endpoint.localURL?.host, "127.0.0.1")
            } else {
                XCTAssertEqual(endpoint.key, "UDP:\(port)")
                XCTAssertNil(endpoint.localURL)
            }
        }
    }
}
