import XCTest
import ServiceManagement
@testable import PulseBar

final class SamplingPolicyTests: XCTestCase {
    func testBackgroundCadence() {
        let ticks = (0..<30).map { SamplingPolicy().plan(tick: $0) }
        XCTAssertEqual(ticks.filter(\.hardware).count, 10)
        XCTAssertEqual(ticks.filter(\.sensors).count, 10)
        XCTAssertEqual(ticks.filter(\.memory).count, 15)
        XCTAssertEqual(ticks.filter(\.processes).count, 6)
        XCTAssertEqual(ticks.filter(\.interfaces).count, 6)
        XCTAssertFalse(ticks.contains(where: \.clients))
    }

    func testDemandFollowsPanelAndTab() {
        for tab in CPUTab.allCases {
            var policy = SamplingPolicy(panel: .detail, section: .cpu, tab: tab)
            let plan = policy.plan(tick: 1)
            XCTAssertTrue(plan.hardware)
            XCTAssertEqual(plan.clients, [.gpu, .energy, .processes].contains(tab))
            XCTAssertEqual(plan.processes, tab != .cores)
            policy.panel = .overview
            XCTAssertFalse(policy.plan(tick: 1).clients)
            policy.panel = .detail
            policy.section = .network
            XCTAssertTrue(policy.plan(tick: 1).interfaces)
            XCTAssertFalse(policy.plan(tick: 1).clients)
        }
    }

    func testLoginActionReflectsOSWithoutRegistration() {
        XCTAssertEqual(LoginAction(status: .enabled), .disable)
        XCTAssertEqual(LoginAction(status: .notRegistered), .enable)
        XCTAssertEqual(LoginAction(status: .requiresApproval), .approve)
    }
}
