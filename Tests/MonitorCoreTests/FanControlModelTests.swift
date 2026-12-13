import XCTest
@testable import MonitorCore

final class FanControlModelTests: XCTestCase {
    func testManualTargetClampsToEachFansActualIndependentLimits() throws {
        let left = FanHardwareLimits(minimumRPM: 1499, maximumRPM: 4296)
        let right = FanHardwareLimits(minimumRPM: 1499, maximumRPM: 4744)
        let leftTarget = try left.validateManualTarget(4500)
        let rightTarget = try right.validateManualTarget(4500)
        XCTAssertEqual(leftTarget.effectiveRPM, 4296)
        XCTAssertTrue(leftTarget.wasClamped)
        XCTAssertEqual(rightTarget.effectiveRPM, 4500)
        XCTAssertFalse(rightTarget.wasClamped)
    }

    func testStoppedAutomaticFanDoesNotImplyManualZeroIsAllowed() throws {
        let limits = FanHardwareLimits(minimumRPM: 1499, maximumRPM: 4296)
        let target = try limits.validateManualTarget(0)
        XCTAssertEqual(target.requestedRPM, 0)
        XCTAssertEqual(target.effectiveRPM, 1499)
        XCTAssertTrue(target.wasClamped)
    }

    func testInvalidReadingsOrNonfiniteTargetsAreRejected() {
        for limits in [FanHardwareLimits(minimumRPM: 5000, maximumRPM: 4000),
                       FanHardwareLimits(minimumRPM: -1, maximumRPM: 4000),
                       FanHardwareLimits(minimumRPM: 0, maximumRPM: 0),
                       FanHardwareLimits(minimumRPM: .nan, maximumRPM: 4000),
                       FanHardwareLimits(minimumRPM: 1499, maximumRPM: .infinity)] {
            XCTAssertFalse(limits.isValid)
            XCTAssertThrowsError(try limits.validateManualTarget(2000)) {
                XCTAssertEqual($0 as? FanTargetValidationError, .invalidHardwareLimits)
            }
        }
        let valid = FanHardwareLimits(minimumRPM: 1499, maximumRPM: 4296)
        for value in [-1.0, Double.nan, Double.infinity, -Double.infinity] {
            XCTAssertThrowsError(try valid.validateManualTarget(value)) {
                XCTAssertEqual($0 as? FanTargetValidationError, .invalidRequestedRPM)
            }
        }
    }

    func testBoundariesAndVeryLargeFiniteValuesNeverTrapConversion() throws {
        let limits = FanHardwareLimits(minimumRPM: 1499, maximumRPM: 4296)
        XCTAssertEqual(try limits.validateManualTarget(1499).effectiveRPM, 1499)
        XCTAssertFalse(try limits.validateManualTarget(4296).wasClamped)
        XCTAssertEqual(try limits.validateManualTarget(.greatestFiniteMagnitude).effectiveRPM, 4296)
        let encoded = try JSONEncoder().encode(try limits.validateManualTarget(4500))
        XCTAssertEqual(try JSONDecoder().decode(ValidatedFanTarget.self, from: encoded).effectiveRPM, 4296)
    }
}
