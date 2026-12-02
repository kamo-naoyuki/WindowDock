import XCTest

@testable import WindowDockCore

final class WorkspaceSnapTests: XCTestCase {
    private let visibleFrame = CGRect(x: 0, y: 24, width: 1440, height: 856)
    private let minimumSize = CGSize(width: 720, height: 480)

    func testTopEdgeSnapsToVisibleFrame() {
        XCTAssertEqual(
            WorkspaceSnap.frame(at: CGPoint(x: 720, y: 878), visibleFrame: visibleFrame, minimumSize: minimumSize),
            visibleFrame
        )
    }

    func testSideEdgesSnapToHalfScreen() {
        XCTAssertEqual(
            WorkspaceSnap.frame(at: CGPoint(x: 2, y: 400), visibleFrame: visibleFrame, minimumSize: minimumSize),
            CGRect(x: 0, y: 24, width: 720, height: 856)
        )
        XCTAssertEqual(
            WorkspaceSnap.frame(at: CGPoint(x: 1438, y: 400), visibleFrame: visibleFrame, minimumSize: minimumSize),
            CGRect(x: 720, y: 24, width: 720, height: 856)
        )
    }

    func testDoesNotSnapAwayFromAnEdgeOrWhenTargetWouldViolateMinimumSize() {
        XCTAssertEqual(
            WorkspaceSnap.frame(at: CGPoint(x: 16, y: 400), visibleFrame: visibleFrame, minimumSize: minimumSize),
            CGRect(x: 0, y: 24, width: 720, height: 856)
        )
        XCTAssertNil(
            WorkspaceSnap.frame(at: CGPoint(x: 17, y: 400), visibleFrame: visibleFrame, minimumSize: minimumSize)
        )
        XCTAssertNil(
            WorkspaceSnap.frame(
                at: CGPoint(x: 2, y: 400), visibleFrame: visibleFrame, minimumSize: CGSize(width: 721, height: 480)
            )
        )
        XCTAssertNil(
            WorkspaceSnap.frame(
                at: CGPoint(x: 720, y: 878), visibleFrame: visibleFrame, minimumSize: CGSize(width: 720, height: 857)
            )
        )
    }

    func testWindowTilesBecomeWorkspaceFramesKeptAtMinimumSizeOnScreen() {
        let leftHalf = CGRect(x: 0, y: 24, width: 720, height: 856)
        XCTAssertEqual(
            WorkspaceSnap.frame(forWindowTile: leftHalf, visibleFrame: visibleFrame, minimumSize: minimumSize),
            leftHalf
        )
        XCTAssertEqual(
            WorkspaceSnap.frame(forWindowTile: visibleFrame, visibleFrame: visibleFrame, minimumSize: minimumSize),
            visibleFrame
        )
        // A quarter shorter than the minimum height grows away from the screen edge it lies against.
        XCTAssertEqual(
            WorkspaceSnap.frame(
                forWindowTile: CGRect(x: 720, y: 24, width: 720, height: 428), visibleFrame: visibleFrame,
                minimumSize: minimumSize
            ),
            CGRect(x: 720, y: 24, width: 720, height: 480)
        )
        XCTAssertEqual(
            WorkspaceSnap.frame(
                forWindowTile: CGRect(x: 0, y: 452, width: 720, height: 428), visibleFrame: visibleFrame,
                minimumSize: minimumSize
            ),
            CGRect(x: 0, y: 400, width: 720, height: 480)
        )
        let withMargins = CGRect(x: 8, y: 32, width: 704, height: 840)
        XCTAssertEqual(
            WorkspaceSnap.frame(forWindowTile: withMargins, visibleFrame: visibleFrame, minimumSize: minimumSize),
            CGRect(x: 8, y: 32, width: 720, height: 840)
        )
    }

    func testOnlyWindowTilesBecomeWorkspaceFrames() {
        for frame in [
            CGRect(x: 300, y: 200, width: 800, height: 500),
            CGRect(x: 0, y: 200, width: 800, height: 500),
            CGRect(x: -250, y: 24, width: 720, height: 856),
        ] {
            XCTAssertNil(
                WorkspaceSnap.frame(forWindowTile: frame, visibleFrame: visibleFrame, minimumSize: minimumSize),
                "\(frame)"
            )
        }
    }
}
