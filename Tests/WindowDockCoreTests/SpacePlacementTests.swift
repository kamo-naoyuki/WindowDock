import XCTest

@testable import WindowDockCore

final class SpacePlacementTests: XCTestCase {
    func testWindowOnAnotherDesktopIsElsewhere() {
        XCTAssertEqual(SpacePlacement.of(window: [2], workspace: [1], shown: [1]), .elsewhere)
        XCTAssertEqual(
            SpacePlacement.of(window: [1], workspace: [2], shown: [1]), .elsewhere,
            "the workspace's desktop isn't shown while the window's is"
        )
        XCTAssertEqual(SpacePlacement.of(window: [3], workspace: [1], shown: [1, 2]), .elsewhere)
    }

    func testWindowSharingASpaceIsSame() {
        XCTAssertEqual(SpacePlacement.of(window: [1], workspace: [1], shown: [1]), .same)
        XCTAssertEqual(SpacePlacement.of(window: [1], workspace: [1], shown: [2]), .same, "both on a hidden desktop")
        XCTAssertEqual(SpacePlacement.of(window: [1, 2, 3], workspace: [2], shown: [1]), .same, "on every desktop")
    }

    func testWindowOnAnotherDisplaysShownSpaceIsBeside() {
        XCTAssertEqual(SpacePlacement.of(window: [2], workspace: [1], shown: [1, 2]), .beside)
    }

    func testUnknownSpacesHaveNoPlacement() {
        XCTAssertNil(SpacePlacement.of(window: [], workspace: [1], shown: [1]), "a minimized window")
        XCTAssertNil(SpacePlacement.of(window: [1], workspace: [], shown: [1]), "a minimized workspace")
        XCTAssertEqual(SpacePlacement.of(window: [2], workspace: [1], shown: []), .elsewhere)
    }
}
