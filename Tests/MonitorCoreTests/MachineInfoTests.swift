import XCTest
@testable import MonitorCore

final class MachineInfoTests: XCTestCase {
    func testFallbacks() {
        XCTAssertEqual(MachineInfo.firstAvailable(nil, "  ", "MacBookPro18,1"), "MacBookPro18,1")
        XCTAssertEqual(MachineInfo.firstAvailable(" Mac mini ", "Mac16,10"), "Mac mini")
        XCTAssertEqual(MachineInfo.firstAvailable(nil, ""), "不可用")
    }

    func testCompactModelAndExpandedProcessor() {
        let mac = MachineInfo(model: "MacBook Pro (16-inch, 2021)", identifier: "MacBookPro18,1",
                              chip: "Apple M1 Pro", system: "macOS", build: "")
        XCTAssertEqual(mac.shortModel, "MacBook Pro")
        let processor = mac.processorDetail(cpu: 10, gpu: 16)
        XCTAssertEqual(processor.title, "Apple M1 Pro（10+16）")
        XCTAssertEqual(processor.help, "CPU 10 核 · GPU 16 核")
        XCTAssertEqual(mac.processorDetail(cpu: 0, gpu: 16).title, mac.chip)
        XCTAssertEqual(mac.processorDetail(cpu: 10, gpu: nil).title, mac.chip)
    }

    func testLocalMachine() {
        let value = MachineInfo.read()
        XCTAssertTrue(value.system.hasPrefix("macOS "))
        if let name = MachineInfo.deviceProperty("product-name"), !name.isEmpty {
            XCTAssertEqual(value.model, name)
        } else {
            XCTAssertEqual(value.model, value.identifier)
        }
        if let chip = MachineInfo.deviceProperty("product-soc-name"), !chip.isEmpty {
            XCTAssertNotEqual(value.chip, "不可用")
        }
    }
}
