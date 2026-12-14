import XCTest
@testable import MonitorCore

final class DiskHistoryTests: XCTestCase {
    func testCapacityBelongsToVolumeAndRatesToSharedDrive() throws {
        func volume(_ available: UInt64, uuid: String?) -> MountedVolume {
            MountedVolume(id: "/Volumes/Private", uuid: uuid, internalDevice: false, device: "disk3",
                          physicalID: 77, fileSystem: "apfs", local: true, total: 10 << 30, available: available << 30)
        }
        let a = volume(2, uuid: UUID().uuidString)
        let b = volume(3, uuid: UUID().uuidString)
        XCTAssertNil(volume(1, uuid: nil).historyKey)
        let drive = StorageDrive(id: 77, device: "disk2", name: "External",
                                 counters: .init(readBytes: 20, writtenBytes: 30, reads: 2, writes: 3),
                                 rates: .init(readBytes: 10, writtenBytes: 20, reads: 1, writes: 2), health: nil)
        var snapshot = SystemSnapshot(timestamp: Date(), cpu: .empty, memory: .empty, network: .empty, disk: .empty, battery: nil)
        snapshot.storage = StorageMetrics(drives: [drive], volumes: [a, b])
        let row = try XCTUnwrap(MetricHistory().sample(snapshot, sensors: .empty, gpu: .empty)[.live].last)
        let keyA = try XCTUnwrap(a.historyKey), keyB = try XCTUnwrap(b.historyKey)
        XCTAssertEqual(row[keyA], 2)
        XCTAssertEqual(row[keyB], 3)
        XCTAssertEqual(row[keyA + ".read"], 10)
        XCTAssertEqual(row[keyB + ".read"], 10)
        XCTAssertEqual(row["read"], 10)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(row), as: UTF8.self).contains("Private"))
    }
}
