import XCTest

@testable import WindowDockCore

final class TabTitlePrefixTests: XCTestCase {
    func testRequiresDistinctNamesWithAUsablePrefix() {
        for names in [[], ["Project"], ["Project", "Project"], ["Project", "Projects"],
                      ["AB one", "AC two"], ["", "Project"]] {
            XCTAssertEqual(TabTitlePrefix.sharedPrefixes(in: names), [:])
        }
    }

    func testUsesTheLongestMatchingPrefixForEachTitle() {
        let names = ["Project / Draft A", "Notes: One", "Project / Final", "Settings",
                     "Project / Draft B", "Notes: Two", "Project / Draft A"]
        XCTAssertEqual(TabTitlePrefix.sharedPrefixes(in: names), [
            "Project / Draft A": "Project / Draft ", "Project / Draft B": "Project / Draft ",
            "Project / Final": "Project / ", "Notes: One": "Notes: ", "Notes: Two": "Notes: ",
        ])
    }

    func testShorterTitleCanUseAnotherMatchButIsNeverShortenedInFull() {
        XCTAssertEqual(TabTitlePrefix.sharedPrefixes(in: ["Work: A", "Work: A1", "Work: A2", "Work: B"]), [
            "Work: A": "Work: ", "Work: A1": "Work: A", "Work: A2": "Work: A", "Work: B": "Work: ",
        ])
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
        XCTAssertEqual(TabTitlePrefix.sharedPrefixes(in: titles), [titles[0]: prefix, titles[1]: prefix])
        XCTAssertEqual(TabTitlePrefix.fittedTitle(titles[0], prefix: prefix) { $0.count <= 4 }, "e\u{301}：設計")
    }

    func testIgnoresLettersOrDigitsSharedInsideAWord() {
        XCTAssertEqual(TabTitlePrefix.sharedPrefixes(in: [
            "2025後半 (1) [自動保存済み]", "プレゼンテーション7 [自動保存済み]", "プレゼンテーション1", "202608_recording_setup",
            "Settings", "Setup guide",
        ]), ["プレゼンテーション7 [自動保存済み]": "プレゼンテーション", "プレゼンテーション1": "プレゼンテーション"])
        let session = "Remote - SSH: Session Troubleshooting — "
        let names = [session + "unsup_se", session + "sdr_predict", session + "streamfm", "IMG_1234", "IMG_1250"]
        XCTAssertEqual(TabTitlePrefix.sharedPrefixes(in: names), [
            names[0]: session, names[1]: session, names[2]: session, names[3]: "IMG_", names[4]: "IMG_",
        ])
    }

    func testCountsScriptChangesAsWordEnds() {
        XCTAssertEqual(TabTitlePrefix.sharedPrefixes(in: ["会議資料Draft", "会議資料Final", "report_v1", "report_v2"]), [
            "会議資料Draft": "会議資料", "会議資料Final": "会議資料", "report_v1": "report_v", "report_v2": "report_v",
        ])
    }
}
