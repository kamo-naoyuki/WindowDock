import XCTest

@testable import WindowDockCore

final class TabApplicationOrderTests: XCTestCase {
    func testCollectsTabsBesideEachApplicationsLeftmostTab() {
        XCTAssertEqual(TabApplicationOrder.indices(for: ["A", "B", "A", "C", "B", "A"]), [0, 2, 5, 1, 4, 3])
        XCTAssertEqual(TabApplicationOrder.indices(for: ["B", "A", "B", "A"]), [0, 2, 1, 3])
    }

    func testLeavesUnidentifiedTabsAsIndependentEntries() {
        XCTAssertEqual(TabApplicationOrder.indices(for: ["A", nil, "B", "A", nil, "B"]), [0, 3, 1, 2, 5, 4])
        XCTAssertEqual(TabApplicationOrder.indices(for: [nil, nil]), [0, 1])
        XCTAssertEqual(TabApplicationOrder.indices(for: []), [])
    }

    func testAlreadyGroupedTabsKeepTheirOrder() {
        let applications: [String?] = ["B", "A", "B", nil, "A", "C"]
        let grouped = TabApplicationOrder.indices(for: applications).map { applications[$0] }
        XCTAssertEqual(TabApplicationOrder.indices(for: grouped), Array(applications.indices))
    }

    func testMovingAnIconKeepsItsWindowsTogetherWithoutReorderingUnrelatedTabs() {
        let groups = ["Code", "A", "B", "Code", "A", "C", "C", nil]
        XCTAssertEqual(TabApplicationOrder.movingIcon(at: 3, before: 6, groups: groups), [1, 2, 4, 0, 3, 5, 6, 7])
        XCTAssertEqual(TabApplicationOrder.movingIcon(at: 0, before: nil, groups: groups), [1, 2, 4, 5, 6, 7, 0, 3])
        XCTAssertEqual(TabApplicationOrder.movingIcon(at: 2, before: 0, groups: [nil, "A", nil]), [2, 0, 1])
    }
}
