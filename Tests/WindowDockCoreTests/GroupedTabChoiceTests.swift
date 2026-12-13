import XCTest
@testable import WindowDockCore

final class GroupedTabChoiceTests: XCTestCase {
    private typealias Tab = GroupedTabChoice.Tab<String>

    func testHistoryStampsEachNewUseAfterTheLastAndForgetsRemovedTabs() {
        var history = TabUseHistory<String>()
        history.recordUse("a")
        history.recordUse("b")
        let b = history.lastUse(of: "b")
        history.recordUse("b")
        XCTAssertEqual(history.lastUse(of: "b"), b)
        history.recordUse("a")
        XCTAssertGreaterThan(history.lastUse(of: "a") ?? .min, b ?? .max)
        history.keep(only: ["b"])
        XCTAssertNil(history.lastUse(of: "a"))
        history.recordUse("a")
        XCTAssertGreaterThan(history.lastUse(of: "a") ?? .min, b ?? .max)
    }

    func testWithoutSelectedOrShownTabsTheMostRecentlyUsedTabIsChosenInsteadOfTheFirst() {
        let tabs = [
            Tab(id: "first", selected: false, displayed: false, lastUse: 2),
            Tab(id: "never", selected: false, displayed: false, lastUse: nil),
            Tab(id: "recent", selected: false, displayed: false, lastUse: 5),
        ]
        XCTAssertEqual(GroupedTabChoice.representative(of: tabs), "recent")
    }

    func testSelectedThenShownTabsTakePrecedenceOverMoreRecentHiddenOnes() {
        let shown = [
            Tab(id: "hidden", selected: false, displayed: false, lastUse: 9),
            Tab(id: "older shown", selected: false, displayed: true, lastUse: 3),
            Tab(id: "newer shown", selected: false, displayed: true, lastUse: 4),
        ]
        XCTAssertEqual(GroupedTabChoice.representative(of: shown), "newer shown")
        let selected = shown + [Tab(id: "selected", selected: true, displayed: true, lastUse: 1)]
        XCTAssertEqual(GroupedTabChoice.representative(of: selected), "selected")
    }

    func testWindowsInCombinedTabsAreNeverChosenEvenIfMostRecentlyUsedOrSelected() {
        let tabs = [
            Tab(id: "older", selected: false, displayed: false, lastUse: 2),
            Tab(id: "combined", selected: true, displayed: true, lastUse: 8, available: false),
            Tab(id: "newer", selected: false, displayed: false, lastUse: 5),
        ]
        XCTAssertEqual(GroupedTabChoice.representative(of: tabs), "newer")
        XCTAssertNil(GroupedTabChoice.representative(of: [tabs[1]]))
    }

    func testTabsNeverUsedFallBackToTabOrder() {
        let tabs = ["a", "b"].map { Tab(id: $0, selected: false, displayed: false, lastUse: nil) }
        XCTAssertEqual(GroupedTabChoice.representative(of: tabs), "a")
        XCTAssertNil(GroupedTabChoice.representative(of: [Tab]()))
    }
}
