import XCTest

@testable import WindowDockCore

final class CombinedTabTitleTests: XCTestCase {
    func testShortensTheLongNameSoTheShortOneStaysWhole() {
        XCTAssertEqual(CombinedTabTitle.fittedWidths([44, 9], available: 29), [20, 9])
        XCTAssertEqual(CombinedTabTitle.fittedWidths([44, 9], available: 100), [44, 9])
    }

    func testSharesTheWidthBetweenLongNames() {
        XCTAssertEqual(CombinedTabTitle.fittedWidths([12, 19, 5], available: 17), [6, 6, 5])
        XCTAssertEqual(CombinedTabTitle.fittedWidths([12, 19], available: -2), [0, 0])
    }
}
