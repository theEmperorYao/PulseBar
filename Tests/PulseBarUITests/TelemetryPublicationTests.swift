import XCTest
import Combine
@testable import PulseBar

final class TelemetryPublicationTests: XCTestCase {
    @MainActor
    func testHiddenPanelKeepsStatusLiveWithoutPublishingViews() async {
        let store = MonitorStore()
        let completed = expectation(description: "Hidden status refresh")
        var updates = 0
        var ticks = 0
        let observer = store.objectWillChange.sink { updates += 1 }
        store.onSample = { [weak store] in
            guard let store else { return }
            ticks += 1
            if ticks == 2 {
                XCTAssertEqual(updates, 0)
                XCTAssertEqual(store.cpuHistory.count, 2)
                store.panelState = .overview
                XCTAssertEqual(updates, 1)
                completed.fulfill()
            }
            updates = 0
        }
        store.start()
        await fulfillment(of: [completed], timeout: 5)
        store.stop()
        observer.cancel()
    }

    @MainActor
    func testLiveTelemetryIsPublishedAsOneCoherentFrame() async {
        let store = MonitorStore()
        store.panelState = .detail
        let completed = expectation(description: "Two real telemetry samples")
        var publications = 0
        var samples = 0
        let observer = store.objectWillChange.sink { publications += 1 }
        store.onSample = { [weak store] in
            guard let store else { return }
            samples += 1
            XCTAssertNotNil(store.snapshot)
            XCTAssertEqual(store.cpuHistory.count, samples)
            XCTAssertEqual(store.memoryHistory.count, samples)
            XCTAssertEqual(store.downloadHistory.count, samples)
            if samples == 2 {
                // After initial core selection, a sample must not issue per-core/per-metric
                // change bursts that re-invalidate an inspector during pointer navigation.
                XCTAssertEqual(publications, 1)
                completed.fulfill()
            }
            publications = 0
        }
        store.start()
        await fulfillment(of: [completed], timeout: 5)
        store.onSample = nil
        observer.cancel()
    }
}
