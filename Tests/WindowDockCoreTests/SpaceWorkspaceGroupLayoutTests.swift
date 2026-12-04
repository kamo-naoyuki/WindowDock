import XCTest

@testable import WindowDockCore

final class SpaceWorkspaceGroupLayoutTests: XCTestCase {
    func testOnlyShownDesktopsWithWindowsButNoWorkspaceNeedOne() {
        XCTAssertEqual(
            SpaceWorkspaceGroupLayout.spacesNeedingWorkspace(
                windows: [[1], [2], [3], [4], [5], []], workspaces: [[1], [3]], shown: [2, 3, 5]
            ),
            [2, 5]
        )
    }

    func testNoDesktopNeedsAWorkspaceWhileTheFirstOneIsShownOrUnknown() {
        XCTAssertEqual(
            SpaceWorkspaceGroupLayout.spacesNeedingWorkspace(windows: [[1], [2]], workspaces: [[1]], shown: [1, 2]),
            []
        )
        XCTAssertEqual(
            SpaceWorkspaceGroupLayout.spacesNeedingWorkspace(windows: [[2]], workspaces: [[]], shown: [2]),
            []
        )
    }

    func testClosesWorkspacesWithoutWindowsOnTheirDesktop() {
        XCTAssertEqual(
            SpaceWorkspaceGroupLayout.workspacesToClose(windows: [[1], [3]], workspaces: [[1], [2], [3]]),
            [1]
        )
    }

    func testNeverClosesTheFirstWorkspaceOrOnesOnUnknownDesktops() {
        XCTAssertEqual(SpaceWorkspaceGroupLayout.workspacesToClose(windows: [[2]], workspaces: [[1], []]), [])
    }

    func testClosesALaterWorkspaceSharingADesktopWithAnEarlierOne() {
        XCTAssertEqual(
            SpaceWorkspaceGroupLayout.workspacesToClose(windows: [[1], [2]], workspaces: [[1], [2], [1], [2]]),
            [2, 3]
        )
    }
}
