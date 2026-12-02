import XCTest

@testable import WindowDockCore

final class LiveFollowCoverageRefreshThrottleTests: XCTestCase {
    func testCoalescesRefreshRequestsWithinAGeneration() {
        var throttle = LiveFollowCoverageRefreshThrottle()

        XCTAssertTrue(throttle.schedule(for: 1))
        XCTAssertFalse(throttle.schedule(for: 1))
        XCTAssertFalse(throttle.schedule(for: 1))
        XCTAssertTrue(throttle.finish(for: 1))
        XCTAssertTrue(throttle.schedule(for: 1))
    }

    func testNewGenerationInvalidatesScheduledRefreshFromPreviousGeneration() {
        var throttle = LiveFollowCoverageRefreshThrottle()

        XCTAssertTrue(throttle.schedule(for: 1))
        XCTAssertTrue(throttle.schedule(for: 2))
        XCTAssertFalse(throttle.finish(for: 1))
        XCTAssertFalse(throttle.schedule(for: 2))
        XCTAssertTrue(throttle.finish(for: 2))
    }
}
