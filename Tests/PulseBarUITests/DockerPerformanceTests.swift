import XCTest
import SwiftUI
@testable import PulseBar

final class DockerPerformanceTests: XCTestCase {
    @MainActor func testDockerPanelCost() async throws {
        guard ProcessInfo.processInfo.environment["PB_DOCKER_BENCH"] == "1" else { return }
        let store = MonitorStore()
        store.activeSection = .developer
        store.developerTab = .docker
        store.panelState = .detail
        let view = DetailView(store: store, enter: {_ in}, close: {}, action: {_,_ in })
        let win = NSWindow(contentRect: NSRect(x: 50,y: 50,width: 440,height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        win.contentView = NSHostingView(rootView: view)
        win.orderFrontRegardless()
        store.start()
        defer { win.orderOut(nil); store.stop() }
        func cost(_ who: Int32) -> Double {
            var r = rusage()
            getrusage(who, &r)
            return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec)/1e6
        }
        try await Task.sleep(for: .seconds(5))
        let app = cost(RUSAGE_SELF), cli = cost(RUSAGE_CHILDREN)
        let start = ProcessInfo.processInfo.systemUptime
        try await Task.sleep(for: .seconds(30))
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        print("Docker benchmark app", 100 * (cost(RUSAGE_SELF)-app)/elapsed, "children",100 * (cost(RUSAGE_CHILDREN)-cli)/elapsed)
    }
}
