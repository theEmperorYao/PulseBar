import XCTest
import MonitorCore
@testable import PulseBar

final class DiskOptionsTests: XCTestCase {
    func testEveryVolumeIsShownInPersistedOrderWithIndependentLimits() throws {
        let disks = try (0..<6).map { index in
            try JSONDecoder().decode(MountedVolume.self, from: Data("""
            {"id":"/Volumes/Disk\(index)","uuid":"\(index)","local":true,"fileSystem":"apfs","total":100000000000,"available":8000000000}
            """.utf8))
        }
        var prefs = DisplayPreferences()
        prefs.diskOptions.order = ["4","3","1"]
        prefs.diskOptions.aliases["4"] = "Work"
        prefs.diskOptions.limits["4"] = .init(value: 9, percentage: false)
        prefs = try JSONDecoder().decode(DisplayPreferences.self, from: JSONEncoder().encode(prefs))
        XCTAssertEqual(prefs.diskOptions.sorted(disks).map(\.key), ["4","3","1","0","2","5"])
        XCTAssertTrue(prefs.lowSpace(disks[4]))
        XCTAssertFalse(prefs.lowSpace(disks[3]))
        XCTAssertEqual(prefs.volumeName(disks[4]), "Work")
        XCTAssertEqual(prefs.volumeValue(disks[4]), "8.0 GB")
        prefs.diskOptions.reading = .freePercent
        XCTAssertEqual(prefs.volumeValue(disks[4]), "8.0%")
    }
}
