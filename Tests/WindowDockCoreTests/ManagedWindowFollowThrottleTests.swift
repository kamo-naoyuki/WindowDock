import XCTest

@testable import WindowDockCore

final class ManagedWindowFollowThrottleTests: XCTestCase {
    func testKeepsLatestFrameUntilRefreshInterval() {
        var throttle = ManagedWindowFollowThrottle(framesPerSecond: 60)
        let first = CGRect(x: 10, y: 0, width: 100, height: 100)
        let second = CGRect(x: 20, y: 0, width: 100, height: 100)
        let latest = CGRect(x: 30, y: 0, width: 100, height: 100)

        XCTAssertEqual(throttle.submit(first, at: 1), first)
        XCTAssertNil(throttle.submit(second, at: 1.005))
        XCTAssertNil(throttle.submit(latest, at: 1.010))
        XCTAssertEqual(throttle.flush(at: 1.017), latest)
    }

    func testFlushDoesNotApplyBeforeRefreshInterval() {
        var throttle = ManagedWindowFollowThrottle(framesPerSecond: 60)
        let frame = CGRect(x: 20, y: 0, width: 100, height: 100)

        XCTAssertEqual(throttle.submit(.zero, at: 1), .zero)
        XCTAssertNil(throttle.submit(frame, at: 1.010))
        XCTAssertNil(throttle.flush(at: 1.015))
        XCTAssertEqual(throttle.flush(at: 1.017), frame)
    }

    func testResetAllowsImmediateNextFrameAndDropsPendingFrame() {
        var throttle = ManagedWindowFollowThrottle(framesPerSecond: 60)
        let frame = CGRect(x: 20, y: 0, width: 100, height: 100)

        XCTAssertEqual(throttle.submit(.zero, at: 1), .zero)
        XCTAssertNil(throttle.submit(frame, at: 1.010))
        throttle.reset()
        XCTAssertNil(throttle.flush(at: 1.020))
        XCTAssertEqual(throttle.submit(frame, at: 1.020), frame)
    }
}
