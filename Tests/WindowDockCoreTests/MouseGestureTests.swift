import CoreGraphics
import Foundation
import WindowDockCore
import XCTest

final class MouseGestureTests: XCTestCase {
    private func recognize(from start: CGPoint, through points: [CGPoint]) -> MouseGestureRecognizer {
        var recognizer = MouseGestureRecognizer(start: start)
        points.forEach { recognizer.move(to: $0) }
        return recognizer
    }

    func testSmallMovesStayAClick() {
        let recognizer = recognize(
            from: CGPoint(x: 100, y: 100),
            through: [CGPoint(x: 110, y: 106), CGPoint(x: 85, y: 92), CGPoint(x: 120, y: 100)]
        )
        XCTAssertTrue(recognizer.isClick)
    }

    func testStrokesFollowTheLongerAxisDespiteWobble() {
        let right = recognize(
            from: CGPoint(x: 100, y: 100),
            through: stride(from: 110, through: 260, by: 10).map { CGPoint(x: CGFloat($0), y: 100 + CGFloat($0 % 30)) }
        )
        XCTAssertEqual(right.strokes, [.right])
        XCTAssertFalse(right.isClick)

        let upLeft = recognize(
            from: CGPoint(x: 100, y: 100), through: [CGPoint(x: 104, y: 60), CGPoint(x: 60, y: 55)]
        )
        XCTAssertEqual(upLeft.strokes, [.up, .left])

        let turnedBack = recognize(
            from: CGPoint(x: 100, y: 100), through: [CGPoint(x: 160, y: 100), CGPoint(x: 100, y: 102)]
        )
        XCTAssertEqual(turnedBack.strokes, [.right, .left])
    }

    func testGesturesAreOneOrTwoDifferentStrokes() {
        XCTAssertEqual(MouseGesture.all.count, 16)
        XCTAssertEqual(Set(MouseGesture.all).count, 16)
        XCTAssertEqual(MouseGesture.all.first?.symbol, "←")
        XCTAssertNil(MouseGesture([]))
        XCTAssertNil(MouseGesture([.left, .left]))
        XCTAssertNil(MouseGesture([.up, .left, .down]))
        XCTAssertEqual(MouseGesture([.down, .right])?.symbol, "↓→")
    }

    func testDefaultsAreOffAndBindTabAndWorkspaceGestures() {
        let configuration = MouseGestureConfiguration.defaults
        XCTAssertFalse(configuration.isEnabled)
        XCTAssertEqual(configuration.action(for: [.left]), .previousTab)
        XCTAssertEqual(configuration.action(for: [.right]), .nextTab)
        XCTAssertEqual(configuration.action(for: [.up]), .previousUsedTab)
        XCTAssertEqual(configuration.action(for: [.down]), .newTab)
        XCTAssertEqual(configuration.action(for: [.up, .left]), .previousWorkspace)
        XCTAssertEqual(configuration.action(for: [.up, .right]), .nextWorkspace)
        // A stroke that turns back cancels the gesture.
        XCTAssertNil(configuration.action(for: [.right, .left]))
        XCTAssertNil(configuration.action(for: [.down, .right]))
        XCTAssertNil(configuration.action(for: [.up, .left, .down]))
        XCTAssertNil(configuration.gesture(for: .releaseTab))
    }

    func testPaneLayoutGesturesAreOptInAndPersistAssignments() throws {
        let bindings: [(String, [MouseGestureDirection])] = [
            ("splitPaneHorizontally", [.down, .right]),
            ("splitPaneVertically", [.down, .left]),
            ("unsplitPanes", [.left, .up]),
            ("togglePanePin", [.right, .up]),
            ("toggleTabPin", [.right, .down]),
        ]
        let older = Data(#"{"isEnabled":true,"bindings":{"nextTab":["right"]}}"#.utf8)
        var configuration = try JSONDecoder().decode(MouseGestureConfiguration.self, from: older)
        for (rawValue, strokes) in bindings {
            let action = try XCTUnwrap(MouseGestureAction(rawValue: rawValue))
            XCTAssertNil(MouseGestureConfiguration.defaults.storedGesture(for: action))
            XCTAssertNil(configuration.storedGesture(for: action))
            XCTAssertFalse(action.isApplicationWide)
            configuration.set(try XCTUnwrap(MouseGesture(strokes)), for: action)
        }

        let data = try JSONEncoder().encode(configuration)
        var restored = try JSONDecoder().decode(MouseGestureConfiguration.self, from: data)
        XCTAssertTrue(restored.isEnabled)
        XCTAssertEqual(restored.action(for: [.right]), .nextTab)
        XCTAssertEqual(restored.action(for: [.left]), .previousTab)
        for (rawValue, strokes) in bindings {
            let action = try XCTUnwrap(MouseGestureAction(rawValue: rawValue))
            XCTAssertEqual(restored.action(for: strokes), action)
            restored.setEnabled(false, for: action)
            XCTAssertNil(restored.action(for: strokes))
            XCTAssertEqual(restored.storedGesture(for: action), MouseGesture(strokes))
        }
    }

    func testTurningOnAnActionPicksAFreeGestureAndConflictsAreReported() throws {
        var configuration = MouseGestureConfiguration.defaults
        configuration.setEnabled(true, for: .findWindow)
        XCTAssertEqual(configuration.gesture(for: .findWindow), MouseGesture([.left, .right]))

        let downRight = MouseGesture([.down, .right])!
        configuration.set(downRight, for: .releaseTab)
        XCTAssertEqual(configuration.action(for: [.down, .right]), .releaseTab)
        XCTAssertEqual(configuration.conflictingAction(for: downRight, excluding: .nextPane), .releaseTab)
        XCTAssertNil(configuration.conflictingAction(for: downRight, excluding: .releaseTab))

        configuration.setEnabled(false, for: .nextTab)
        XCTAssertNil(configuration.action(for: [.right]))
        XCTAssertEqual(configuration.storedGesture(for: .nextTab), MouseGesture([.right]))
        configuration.set(MouseGesture([.right])!, for: .nextPane)
        XCTAssertEqual(configuration.conflictingAction(for: MouseGesture([.right])!, excluding: .nextTab), .nextPane)
        // Turning Next Tab back on can't take → from Next Pane, so it gets a free gesture.
        configuration.setEnabled(true, for: .nextTab)
        XCTAssertEqual(configuration.action(for: [.right]), .nextPane)
        let reassigned = try XCTUnwrap(configuration.gesture(for: .nextTab))
        XCTAssertNotEqual(reassigned, MouseGesture([.right]))
        XCTAssertNil(configuration.conflictingAction(for: reassigned, excluding: .nextTab))
    }

    func testSavedSettingsRoundTripAndGainNewDefaults() throws {
        var configuration = MouseGestureConfiguration.defaults
        configuration.isEnabled = true
        configuration.set(MouseGesture([.down, .right])!, for: .nextTab)
        configuration.setEnabled(false, for: .newTab)
        let data = try JSONEncoder().encode(configuration)
        XCTAssertEqual(try JSONDecoder().decode(MouseGestureConfiguration.self, from: data), configuration)

        XCTAssertEqual(
            try JSONDecoder().decode(MouseGestureConfiguration.self, from: Data("{}".utf8)), .defaults
        )
        let older = Data(#"{"isEnabled":true,"bindings":{"findWindow":["left"]}}"#.utf8)
        let decoded = try JSONDecoder().decode(MouseGestureConfiguration.self, from: older)
        XCTAssertTrue(decoded.isEnabled)
        XCTAssertEqual(decoded.action(for: [.left]), .findWindow)
        XCTAssertNil(decoded.gesture(for: .previousTab))
        XCTAssertEqual(decoded.action(for: [.right]), .nextTab)

        let invalid = Data(#"{"bindings":{"nextTab":["left","left"]}}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(MouseGestureConfiguration.self, from: invalid))
    }
}
