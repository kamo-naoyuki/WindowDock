import XCTest

@testable import WindowDockCore

final class PaneRatioTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 1016, height: 608)

    func testPresetsHaveOneShareForEachPane() {
        for count in 2 ... PaneLayout.maximumDivisions {
            let presets = PaneRatio.presets(count: count)
            XCTAssertFalse(presets.isEmpty)
            XCTAssertTrue(presets.allSatisfy { $0.count == count })
            XCTAssertTrue(presets.contains { PaneRatio.matches($0, Array(repeating: 1, count: count)) })
        }
        XCTAssertTrue(PaneRatio.presets(count: 1).isEmpty)
        XCTAssertEqual(PaneRatio.title([2, 1, 1]), "2 : 1 : 1")
    }

    func testPercentagesAddUpToOneHundred() {
        XCTAssertEqual(PaneRatio.percentages([700, 300]), [70, 30])
        XCTAssertEqual(PaneRatio.percentages([1, 1, 1]).reduce(0, +), 100)
        XCTAssertEqual(PaneRatio.percentages([1, 2]), [33, 67])
        XCTAssertEqual(PaneRatio.percentages([0, 0]), [0, 0])
    }

    func testMatchingTellsThirtyPercentFromOneThird() {
        XCTAssertTrue(PaneRatio.matches([300, 700], [30, 70]))
        XCTAssertFalse(PaneRatio.matches([300, 700], [1, 2]))
        XCTAssertFalse(PaneRatio.matches([1, 1], [1, 1, 1]))
    }

    func testFitsKeepsMinimums() {
        XCTAssertTrue(PaneRatio.fits([30, 70], available: 1000, minimums: [300, 0]))
        XCTAssertFalse(PaneRatio.fits([30, 70], available: 1000, minimums: [320, 0]))
    }

    func testParseAcceptsCommonSeparatorsAndRejectsUnusableRatios() {
        XCTAssertEqual(PaneRatio.parse("50:30:20", count: 3), [50, 30, 20])
        XCTAssertEqual(PaneRatio.parse(" 2 1 1 ", count: 3), [2, 1, 1])
        XCTAssertEqual(PaneRatio.parse("70：30", count: 2), [70, 30])
        XCTAssertEqual(PaneRatio.parse("1.5 / 1", count: 2), [1.5, 1])
        for text in ["", "50:50", "50:30:x", "50:0:50", "50:-1:51", "98:1:1", "nan:1:1"] {
            XCTAssertNil(PaneRatio.parse(text, count: 3), text)
        }
    }

    func testSnappingPicksTheNearestRoundRatioWithinReach() {
        XCTAssertEqual(PaneRatio.snapped(first: 505, total: 1000), 500, accuracy: 0.001)
        XCTAssertEqual(PaneRatio.snapped(first: 304, total: 1000), 300, accuracy: 0.001)
        XCTAssertEqual(PaneRatio.snapped(first: 330, total: 1000), 1000 / 3, accuracy: 0.001)
        XCTAssertEqual(PaneRatio.snapped(first: 420, total: 1000), 420)
    }

    func testNestedSplitsAlongOneAxisFormOneRun() throws {
        // What splitting the right pane again makes: it looks like three columns.
        let layout = PaneLayout.split(
            axis: .horizontal, weights: [1, 1],
            children: [.pane, .split(axis: .horizontal, weights: [1, 1], children: [.pane, .pane])]
        )
        for pane in 0 ..< 3 {
            let tracks = try XCTUnwrap(layout.tracks(containingPaneAt: pane, axis: .horizontal, in: bounds))
            XCTAssertEqual(tracks.path, [])
            XCTAssertEqual(tracks.lengths.count, 3)
            let resized = try XCTUnwrap(layout.settingRatio([50, 30, 20], of: tracks))
            let widths = try XCTUnwrap(resized.geometry(in: bounds)).panes.map(\.width)
            for (width, expected) in zip(widths, [500, 300, 200] as [CGFloat]) {
                XCTAssertEqual(width, expected, accuracy: 0.001)
            }
        }
        XCTAssertNil(layout.tracks(containingPaneAt: 0, axis: .vertical, in: bounds))
    }

    func testRatioChangesOnlyTheNearestRunOfThePane() throws {
        let rows = PaneLayout.split(axis: .vertical, weights: [1, 1], children: [
            .pane, .split(axis: .horizontal, weights: [1, 1], children: [.pane, .pane]),
        ])
        let layout = PaneLayout.split(axis: .horizontal, weights: [3, 1], children: [rows, .pane])
        let inner = try XCTUnwrap(layout.tracks(containingPaneAt: 2, axis: .horizontal, in: bounds))
        XCTAssertEqual(inner.path, [0, 1])
        let outer = try XCTUnwrap(layout.tracks(containingPaneAt: 0, axis: .horizontal, in: bounds))
        XCTAssertEqual(outer.path, [])
        XCTAssertEqual(outer.lengths.count, 2)

        let before = try XCTUnwrap(layout.geometry(in: bounds)).panes
        let after = try XCTUnwrap(layout.settingRatio([1, 2], of: inner)?.geometry(in: bounds)).panes
        XCTAssertEqual(after[0], before[0])
        XCTAssertEqual(after[3], before[3])
        XCTAssertEqual(after[2].width, after[1].width * 2, accuracy: 0.001)
    }

    func testRatioKeepsPaneMinimums() throws {
        let layout = PaneLayout.grid(columnWeights: [1, 1, 1], rowWeights: [1])
        let minimums = [0: CGSize(width: 400, height: 0)]
        let tracks = try XCTUnwrap(
            layout.tracks(containingPaneAt: 1, axis: .horizontal, in: bounds, minimums: minimums)
        )
        XCTAssertEqual(tracks.minimums, [400, 0, 0])
        let resized = try XCTUnwrap(layout.settingRatio([1, 1, 2], of: tracks))
        let widths = try XCTUnwrap(resized.geometry(in: bounds)).panes.map(\.width)
        XCTAssertEqual(widths[0], 400, accuracy: 0.001)
        XCTAssertEqual(widths[2], widths[1] * 2, accuracy: 0.001)
        XCTAssertNil(layout.settingRatio([1, 1], of: tracks))
    }
}
