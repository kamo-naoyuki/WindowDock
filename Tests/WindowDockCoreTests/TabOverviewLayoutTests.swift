import CoreGraphics
@testable import WindowDockCore
import XCTest

final class TabOverviewLayoutTests: XCTestCase {
    func testFourItemsInWideAreaUseOneRowAndStayInside() {
        let bounds = CGRect(x: 0, y: 0, width: 1600, height: 500)
        let frames = TabOverviewLayout.frames(count: 4, in: bounds)
        XCTAssertEqual(Set(frames.map(\.minY)).count, 1)
        for frame in frames {
            XCTAssertTrue(bounds.contains(frame))
            XCTAssertEqual(frame.width / frame.height, 1.6, accuracy: 0.001)
        }
        for (a, b) in zip(frames, frames.dropFirst()) {
            XCTAssertLessThan(a.maxX, b.minX)
        }
    }

    func testFourItemsInSquareAreaUseTwoRowsInReadingOrder() {
        let frames = TabOverviewLayout.frames(count: 4, in: CGRect(x: 0, y: 0, width: 1000, height: 1000))
        XCTAssertEqual(frames[0].minY, frames[1].minY)
        XCTAssertLessThan(frames[0].minX, frames[1].minX)
        XCTAssertLessThan(frames[1].maxY, frames[2].minY)
    }

    func testLastPartialRowIsCentered() {
        let bounds = CGRect(x: 100, y: 50, width: 1000, height: 1000)
        let frames = TabOverviewLayout.frames(count: 3, in: bounds)
        XCTAssertLessThan(frames[1].maxY, frames[2].minY)
        XCTAssertEqual(frames[2].midX, bounds.midX, accuracy: 0.001)
        XCTAssertTrue(frames.allSatisfy(bounds.contains))
    }

    func testEmptyInputs() {
        XCTAssertTrue(TabOverviewLayout.frames(count: 0, in: CGRect(x: 0, y: 0, width: 100, height: 100)).isEmpty)
        XCTAssertTrue(TabOverviewLayout.frames(count: 2, in: .zero).isEmpty)
        XCTAssertNil(TabOverviewLayout.index(moving: .right, from: nil, frames: [], start: 0))
    }

    /// Three thumbnails over two centered below them.
    private let grid = [
        CGRect(x: 0, y: 0, width: 100, height: 60), CGRect(x: 124, y: 0, width: 100, height: 60),
        CGRect(x: 248, y: 0, width: 100, height: 60),
        CGRect(x: 62, y: 84, width: 100, height: 60), CGRect(x: 186, y: 84, width: 100, height: 60),
    ]

    private func move(_ direction: TabOverviewDirection, from selected: Int?, start: Int = 0) -> Int? {
        TabOverviewLayout.index(moving: direction, from: selected, frames: grid, start: start)
    }

    func testFirstArrowPicksTheTabNextToTheCurrentOne() {
        XCTAssertEqual(move(.right, from: nil, start: 2), 2)
        XCTAssertEqual(move(.down, from: nil, start: 2), 2)
        XCTAssertEqual(move(.left, from: nil, start: 2), 1)
        XCTAssertEqual(move(.up, from: nil, start: 2), 1)
        XCTAssertEqual(move(.right, from: nil, start: 5), 0)
        XCTAssertEqual(move(.left, from: nil, start: 0), 4)
        XCTAssertEqual(move(.right, from: 7, start: 1), 1)
    }

    func testLeftAndRightFollowReadingOrderAndWrap() {
        XCTAssertEqual(move(.right, from: 2), 3)
        XCTAssertEqual(move(.left, from: 3), 2)
        XCTAssertEqual(move(.right, from: 4), 0)
        XCTAssertEqual(move(.left, from: 0), 4)
    }

    func testUpAndDownPickTheNearestThumbnailInTheNextRowAndStopAtTheEdge() {
        XCTAssertEqual(move(.down, from: 0), 3)
        XCTAssertEqual(move(.down, from: 2), 4)
        XCTAssertEqual(move(.down, from: 1), 3)
        XCTAssertEqual(move(.up, from: 4), 1)
        XCTAssertEqual(move(.up, from: 3), 0)
        XCTAssertEqual(move(.up, from: 1), 1)
        XCTAssertEqual(move(.down, from: 4), 4)
    }
}
