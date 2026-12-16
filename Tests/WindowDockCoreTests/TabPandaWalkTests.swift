import XCTest

@testable import WindowDockCore

final class TabPandaWalkTests: XCTestCase {
    func testStandsUpWalksWithAlternatingFeetThenLiesDownOnDestination() {
        let start = CGPoint(x: 180, y: 58)
        let end = CGPoint(x: 30, y: 2)
        let walk = TabPandaWalk(from: start, to: end)
        XCTAssertEqual(walk.frames.first?.pose, .asleep)
        XCTAssertEqual(walk.frames.last?.pose, .asleep)
        XCTAssertGreaterThan(walk.duration, 2)
        var feet = Set<Bool>()
        for frame in walk.frames {
            if case .walking(let phase, let left) = frame.pose {
                XCTAssertTrue(left)
                if abs(sin(phase)) > 0.5 { feet.insert(sin(phase) > 0) }
            } else {
                XCTAssertTrue(frame.position == start || frame.position == end)
            }
        }
        XCTAssertEqual(feet.count, 2)
        XCTAssertTrue(walk.frames.contains { $0.position == start && $0.pose == .rising(0) })
        XCTAssertTrue(walk.frames.contains { $0.position == end && $0.pose == .rising(0) })
        for (a, b) in zip(walk.frames, walk.frames.dropFirst()) {
            XCTAssertGreaterThanOrEqual(a.position.x, b.position.x)
            XCTAssertGreaterThanOrEqual(a.position.y, b.position.y)
        }
    }

    func testRedirectSkipsWakeupAndLongWalksAreBounded() {
        let start = CGPoint(x: 45, y: 10)
        let far = CGPoint(x: 3000, y: 10)
        let walk = TabPandaWalk(from: start, to: far, continuing: true)
        XCTAssertEqual(walk.frames.first?.position, start)
        XCTAssertEqual(walk.frames.first?.pose, .walking(phase: 0, left: false))
        XCTAssertEqual(walk.frames.last?.position, far)
        XCTAssertEqual(walk.frames.last?.pose, .asleep)
        XCTAssertLessThan(walk.duration, 6)
        XCTAssertGreaterThan(walk.duration, TabPandaWalk(from: start, to: .zero).duration)
    }
}
