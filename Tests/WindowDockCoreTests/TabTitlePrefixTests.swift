import XCTest

@testable import WindowDockCore

final class TabTitlePrefixTests: XCTestCase {
    func testFindsTheSharedPrefixOnlyWhenNamesDiffer() {
        XCTAssertEqual(TabTitlePrefix.sharedPrefix(in: ["Project / Alpha", "Project / Beta"]), "Project / ")
        for names in [[], ["Project"], ["Project", "Project"], ["Project", "Projects"],
                      ["AB one", "AC two"], ["", "Project"]] {
            XCTAssertEqual(TabTitlePrefix.sharedPrefix(in: names), "")
        }
    }

    func testKeepsMoreOfThePrefixWhenThereIsRoom() {
        let title = "abcdefghXYZ"
        XCTAssertEqual(TabTitlePrefix.fittedTitle(title, prefix: "abcdefgh") { $0.count <= 11 }, title[...])
        XCTAssertEqual(TabTitlePrefix.fittedTitle(title, prefix: "abcdefgh") { $0.count <= 8 }, "defghXYZ")
        XCTAssertEqual(TabTitlePrefix.fittedTitle(title, prefix: "abcdefgh") { $0.count <= 5 }, "ghXYZ")
        XCTAssertEqual(TabTitlePrefix.fittedTitle(title, prefix: "abcdefgh") { $0.count <= 3 }, "ghXYZ")
    }

    func testUsesMeasuredWidthsInsteadOfCharacterCounts() {
        let result = TabTitlePrefix.fittedTitle("iiiiWWW", prefix: "iiii") {
            $0.reduce(0) { $0 + ($1 == "W" ? 3 : 1) } <= 12
        }
        XCTAssertEqual(result, "iiiWWW")
    }

    func testDoesNotSplitComposedCharacters() {
        let prefix = "資料👩‍💻e\u{301}："
        let titles = [prefix + "設計", prefix + "実装"]
        XCTAssertEqual(TabTitlePrefix.sharedPrefix(in: titles), prefix)
        XCTAssertEqual(TabTitlePrefix.fittedTitle(titles[0], prefix: prefix) { $0.count <= 4 }, "e\u{301}：設計")
    }
}
