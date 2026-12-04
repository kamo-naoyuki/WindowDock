import WindowDockCore
import XCTest

final class KeyboardShortcutTests: XCTestCase {
    func testDefaultsPreserveExistingShortcutsWithoutConflicts() {
        let configuration = KeyboardShortcutConfiguration.defaults

        XCTAssertEqual(configuration.bindings.count, KeyboardShortcutAction.allCases.count)
        XCTAssertTrue(KeyboardShortcutAction.allCases.allSatisfy { configuration.binding(for: $0) != nil })
        for action in KeyboardShortcutAction.allCases {
            guard let shortcut = configuration.binding(for: action) else {
                return XCTFail("Missing default for \(action)")
            }
            XCTAssertNil(configuration.conflictingAction(for: shortcut, excluding: action))
        }
        XCTAssertEqual(configuration.binding(for: .nextTab)?.keyCode, 48)
        XCTAssertEqual(configuration.binding(for: .nextTab)?.modifiers, .control)
        XCTAssertEqual(configuration.binding(for: .previousTab)?.modifiers, [.control, .shift])
    }

    func testMatchingRequiresTheExactKeyAndModifiers() {
        let shortcut = KeyboardShortcut(keyCode: 48, modifiers: [.control, .shift], characters: "\t")

        XCTAssertTrue(shortcut.matches(keyCode: 48, modifiers: [.control, .shift]))
        XCTAssertFalse(shortcut.matches(keyCode: 48, modifiers: .control))
        XCTAssertFalse(shortcut.matches(keyCode: 49, modifiers: [.control, .shift]))
    }

    func testConfigurationDetectsConflictsAndCanDisableBindings() {
        var configuration = KeyboardShortcutConfiguration.defaults
        let nextTab = try! XCTUnwrap(configuration.binding(for: .nextTab))

        XCTAssertEqual(configuration.conflictingAction(for: nextTab, excluding: .previousTab), .nextTab)
        configuration.setEnabled(false, for: .nextTab)
        XCTAssertNil(configuration.binding(for: .nextTab))
        XCTAssertNil(configuration.conflictingAction(for: nextTab, excluding: .previousTab))
        configuration.set(nextTab, for: .nextTab)
        XCTAssertTrue(configuration.matches(.nextTab, keyCode: 48, modifiers: .control))
    }

    func testConfigurationRoundTripsAndAddsDefaultsForNewActions() throws {
        var configuration = KeyboardShortcutConfiguration.defaults
        configuration.setEnabled(false, for: .nextTab)
        configuration.revealTabBarWithControlShift = false

        let data = try JSONEncoder().encode(configuration)
        let decoded = try JSONDecoder().decode(KeyboardShortcutConfiguration.self, from: data)

        XCTAssertEqual(decoded, configuration)
        XCTAssertNil(decoded.binding(for: .nextTab))
        XCTAssertNotNil(decoded.binding(for: .findWindow))
        XCTAssertFalse(decoded.revealTabBarWithControlShift)
    }

    func testTabOverviewSettingsDefaultForOldDataRoundTripAndClamp() throws {
        let old = try JSONDecoder().decode(
            KeyboardShortcutConfiguration.self, from: Data(#"{"revealTabBarWithControlShift":true}"#.utf8)
        )
        XCTAssertTrue(old.showTabOverview)
        XCTAssertEqual(old.tabOverviewDelay, 0.4)

        var configuration = KeyboardShortcutConfiguration.defaults
        configuration.showTabOverview = false
        configuration.tabOverviewDelay = 1.2
        let decoded = try JSONDecoder().decode(
            KeyboardShortcutConfiguration.self, from: JSONEncoder().encode(configuration)
        )
        XCTAssertFalse(decoded.showTabOverview)
        XCTAssertEqual(decoded.tabOverviewDelay, 1.2)

        configuration.tabOverviewDelay = -1
        XCTAssertEqual(configuration.tabOverviewDelay, 0)
        configuration.tabOverviewDelay = 99
        XCTAssertEqual(configuration.tabOverviewDelay, 3)
        let stored = try JSONDecoder().decode(
            KeyboardShortcutConfiguration.self, from: Data(#"{"tabOverviewDelay":-5}"#.utf8)
        )
        XCTAssertEqual(stored.tabOverviewDelay, 0)
    }

    func testRejectsReservedShortcutsAndAllowsModifiedShortcuts() {
        XCTAssertFalse(KeyboardShortcut(keyCode: 12, modifiers: .command, characters: "q").isValid)
        XCTAssertFalse(KeyboardShortcut(keyCode: 49, modifiers: .command, characters: " ").isValid)
        XCTAssertFalse(KeyboardShortcut(keyCode: 43, modifiers: .command, characters: ",").isValid)
        XCTAssertFalse(KeyboardShortcut(keyCode: 12, modifiers: [], characters: "q").isValid)
        XCTAssertTrue(KeyboardShortcut(keyCode: 12, modifiers: .option, characters: "q").isValid)
    }
}
