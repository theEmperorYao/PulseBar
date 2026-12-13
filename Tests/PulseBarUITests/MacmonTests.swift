import XCTest
import SwiftUI
import MonitorCore
@testable import PulseBar

final class MacmonTests: XCTestCase {
    func testBreakdownExcludesSystemAndKeepsAbsentValuesMissing() {
        let parts = EnergyPart.parts(["System": 20, "Chip": 10, "CPU": 3, "GPU": 2, "ANE": 0])
        XCTAssertEqual(parts.last?.value, 5)
        XCTAssertEqual(parts.first { $0.id == "ANE" }?.value, 0)
        XCTAssertNil(parts.first { $0.id == "DRAM" }?.value)
        XCTAssertEqual(parts.compactMap(\.value).reduce(0,+), 10)
    }

    @MainActor func testIntegratedSamplingAndPanel() async throws {
        let store = MonitorStore()
        let ready = expectation(description: "Power counters sampled")
        let path = ProcessInfo.processInfo.environment["PB_ENERGY_PREVIEW"]
        let samples = path == nil ? 3 : 24
        var ticks = 0
        store.onSample = {
            ticks += 1
            if ticks == samples { ready.fulfill() }
        }
        store.panelState = .detail
        store.cpuTab = .energy
        store.start()
        await fulfillment(of: [ready], timeout: Double(samples + 10))
        store.onSample = nil
        let chip = try XCTUnwrap(store.snapshot?.chip)
        guard let metrics = chip.macmon else { throw XCTSkip("No CLPC support") }
        XCTAssertGreaterThan(metrics.tiers.count, 0)
        XCTAssertGreaterThan(try XCTUnwrap(chip.watts["Chip"]), 0)
        XCTAssertNotNil(store.history[.live].last?["watts.CPU"])
        XCTAssertFalse(store.powerLeaders.compactMap { $0 }.isEmpty)
        XCTAssertTrue(store.processEnergy.keys.allSatisfy(Set(store.processes.map(\.id)).contains))
        print("CLPC",chip.watts,"GPU clients",store.processEnergy.values.filter { $0.gpuPercent != nil }.count)
        let view = EnergyPanel(store: store).padding(14).frame(width:440).background(Color(nsColor:.windowBackgroundColor)).environment(\.colorScheme,.dark).environment(\.isEnabled, true).environment(\.controlActiveState,.key)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.width, 440)
        XCTAssertGreaterThan(host.bounds.height, 300)
        if let path {
            try await Task.sleep(nanoseconds: 250_000_000)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
        }
    }
}
