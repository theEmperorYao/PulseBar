import XCTest
@testable import MonitorCore

final class OverviewHoverTests: XCTestCase {
    func testSweepWaitsOnlyWhileMovingQuicklyInsideAnOpenInspector() {
        typealias Policy = OverviewHoverPolicy<String>
        let delay = Policy.presentationDelay(detailVisible: true)
        let moving = CGPoint(x: 0, y: 21)
        XCTAssertTrue(Policy.isSweeping(from: .zero, to: moving, delay: delay))
        XCTAssertTrue(Policy.isSweeping(from: moving, to: .zero, delay: delay))
        XCTAssertFalse(Policy.isSweeping(from: moving, to: moving, delay: delay))
        XCTAssertFalse(Policy.isSweeping(from: .zero, to: CGPoint(x: 80, y: 4), delay: delay))
        XCTAssertFalse(Policy.isSweeping(from: .zero, to: moving, delay: Policy.presentationDelay(detailVisible: false)))
        XCTAssertFalse(Policy.isSweeping(from: .zero, to: moving, delay: 0.12))
    }

    func testMovingBetweenRowsProducesFreshTickets() throws {
        var policy = OverviewHoverPolicy<String>()
        let cpu = try XCTUnwrap(policy.update(section: "cpu", location: CGPoint(x: 20, y: 100)))
        let memory = try XCTUnwrap(policy.update(section: "memory", location: CGPoint(x: 20, y: 180)))
        let network = try XCTUnwrap(policy.update(section: "network", location: CGPoint(x: 20, y: 260)))
        XCTAssertFalse(policy.isCurrent(cpu))
        XCTAssertFalse(policy.isCurrent(memory))
        XCTAssertTrue(policy.isCurrent(network))
    }

    func testMovementWithinRowDoesNotRestartDwellDelay() throws {
        var policy = OverviewHoverPolicy<String>()
        let ticket = try XCTUnwrap(policy.update(section: "cpu", location: CGPoint(x: 20, y: 100)))
        XCTAssertNil(policy.update(section: "cpu", location: CGPoint(x: 40, y: 105)))
        XCTAssertTrue(policy.isCurrent(ticket))
    }

    func testLeavingOrEnteringGapCancelsPreviousRow() throws {
        var policy = OverviewHoverPolicy<String>()
        let ticket = try XCTUnwrap(policy.update(section: "cpu", location: CGPoint(x: 20, y: 100)))
        XCTAssertNil(policy.update(section: nil, location: CGPoint(x: 20, y: 80)))
        XCTAssertFalse(policy.isCurrent(ticket))
        let next = try XCTUnwrap(policy.update(section: "memory", location: CGPoint(x: 20, y: 180)))
        policy.leave()
        XCTAssertFalse(policy.isCurrent(next))
    }

    func testScrollSuppressesStationaryRowUntilPointerActuallyMoves() throws {
        var policy = OverviewHoverPolicy<String>()
        let point = CGPoint(x: 20, y: 100)
        _ = policy.update(section: "cpu", location: point)
        policy.suppressUntilMovement(at: point)
        XCTAssertNil(policy.update(section: "cpu", location: point))
        XCTAssertNil(policy.update(section: "cpu", location: CGPoint(x: 20.2, y: 100)))
        let next = try XCTUnwrap(policy.update(section: "cpu", location: CGPoint(x: 23, y: 100)))
        XCTAssertTrue(policy.isCurrent(next))
    }

    func testModalCancelsPendingAndCannotSwitchUntilFreshMovement() throws {
        var policy = OverviewHoverPolicy<String>()
        let ticket = try XCTUnwrap(policy.update(section: "cpu", location: CGPoint(x: 20, y: 100)))
        XCTAssertNil(policy.update(section: "memory", location: CGPoint(x: 20, y: 180), interacting: true))
        XCTAssertFalse(policy.isCurrent(ticket))
        XCTAssertNil(policy.update(section: "memory", location: CGPoint(x: 20, y: 180)))
        XCTAssertNotNil(policy.update(section: "memory", location: CGPoint(x: 20, y: 185)))
    }

    func testReentryAfterLeaveDoesNotDependOnPinState() {
        // Pinning controls lifetime outside this navigation policy, so a selected process or
        // pinned detail cannot prevent subsequent overview row selection.
        var policy = OverviewHoverPolicy<String>()
        _ = policy.update(section: "cpu", location: CGPoint(x: 20, y: 100))
        policy.leave()
        XCTAssertEqual(policy.update(section: "network", location: CGPoint(x: 20, y: 260))?.section, "network")
    }
    func testEstablishedInspectorKeepsDwellWithinOneFrameAt60Hz() {
        // A new inspector filters accidental flyovers, but moving through an open one
        // must not incur the old 220ms delay at every row.
        XCTAssertLessThanOrEqual(OverviewHoverPolicy<String>.presentationDelay(detailVisible: true), 1.0 / 60.0)
        XCTAssertGreaterThanOrEqual(OverviewHoverPolicy<String>.presentationDelay(detailVisible: false), 0.1)
        XCTAssertLessThanOrEqual(OverviewHoverPolicy<String>.presentationDelay(detailVisible: false), 0.11)
    }

    func testRapidSweepCannotQueueAChainOfStalePresentations() throws {
        var policy = OverviewHoverPolicy<String>()
        var tickets: [OverviewHoverPolicy<String>.Ticket] = []
        for (index, section) in ["cpu", "memory", "network", "disk", "sensors"].enumerated() {
            let ticket = try XCTUnwrap(policy.update(section: section, location: CGPoint(x: 20, y: CGFloat(100 + index * 60))))
            tickets.append(ticket)
            for offset in 0..<20 {
                XCTAssertNil(policy.update(section: section, location: CGPoint(x: CGFloat(20 + offset), y: CGFloat(100 + index * 60))))
            }
        }
        XCTAssertEqual(tickets.filter(policy.isCurrent).count, 1)
        XCTAssertEqual(policy.pending?.section, "sensors")
    }


    func testDiagonalCrossingProtectsEitherSideWithoutSlowingVerticalNavigation() {
        typealias Policy = OverviewHoverPolicy<String>
        let start = CGPoint(x: 110, y: 90)
        let quick = Policy.presentationDelay(detailVisible: true)
        for edge: CGFloat in [0, 272] {
            let dx: CGFloat = edge == 0 ? -20 : 20
            let crossing = Policy.crossingDelay(from: start, to: CGPoint(x: 110+dx, y: 108), edge: edge)
            XCTAssertGreaterThan(crossing, quick)
            XCTAssertLessThanOrEqual(crossing, 0.12)
            XCTAssertEqual(Policy.crossingDelay(from: start, to: CGPoint(x: 110-dx, y: 108), edge: edge), quick)
            XCTAssertEqual(Policy.crossingDelay(from: start, to: CGPoint(x: 111, y: 130), edge: edge), quick)
        }
        XCTAssertEqual(Policy.crossingDelay(from: nil, to: start, edge: nil), Policy.presentationDelay(detailVisible: false))
    }
}
