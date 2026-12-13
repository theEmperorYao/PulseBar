import XCTest
import SwiftUI
import MonitorCore
@testable import PulseBar

final class StableSlotsTests: XCTestCase {
    private struct Reading: Identifiable {
        let id: Int
        let rate: Int
    }

    func testRefreshReplacesValuesInPlaceAndOnlyReusesFreeSlots() {
        var slots = StableSlots<Reading>(count: 3)
        slots.update([Reading(id: 1, rate: 80), Reading(id: 2, rate: 70)])
        slots.update([Reading(id: 2, rate: 95), Reading(id: 1, rate: 40), Reading(id: 3, rate: 1)])
        XCTAssertEqual(slots.items.map { $0?.rate }, [40, 95, 1])
        slots.update([Reading(id: 3, rate: 9)])
        XCTAssertEqual(slots.items.map { $0?.id }, [nil, nil, 3])
        slots.update([Reading(id: 4, rate: 20), Reading(id: 3, rate: 10)])
        XCTAssertEqual(slots.items.map { $0?.id }, [4, nil, 3])
        slots.update([])
        XCTAssertEqual(slots.items.map { $0?.id }, [nil, nil, nil])
    }

    @MainActor func testProcessNavigationPreservesExplicitPinChoice() async {
        let store = MonitorStore()
        let process = ProcessReading(identity: ProcessIdentity(pid: 42, startTime: 1, uid: 501),
            name: "Fixture", executablePath: "", cpuPercent: 0, residentBytes: 0,
            canTerminate: false, restrictionReason: nil)
        for pinned in [false, true] {
            store.isPinned = pinned
            store.showProcesses()
            store.selectProcess(process)
            XCTAssertEqual(store.isPinned, pinned)
        }
    }

    @MainActor func testTrafficTableHeightWhileLoadingAndChangingMembership() async {
        _ = NSApplication.shared
        var slots = StableSlots<ProcessTraffic.Row>(count: 6)
        let rows = (1...6).map { index -> ProcessTraffic.Row in
            let process = ProcessReading(identity: .init(pid: Int32(index), startTime: 1, uid: 501),
                name: String(repeating: "Long helper name ", count: 6), executablePath: "",
                cpuPercent: 0, residentBytes: 0, canTerminate: false, restrictionReason: nil)
            return .init(process: process, download: 998_123_000, upload: 123_456_000)
        }
        let heights = [0, 1, 6, 2, 0].map { count -> CGFloat in
            slots.update(Array(rows.prefix(count)))
            let view = TrafficTable(slots: slots, message: "正在采样…").frame(width: 396)
            return NSHostingView(rootView: view).fittingSize.height
        }
        print("Traffic table heights (pt):", heights)
        XCTAssertGreaterThan(heights[0], 100)
        XCTAssertEqual(Set(heights).count, 1)
    }
}
