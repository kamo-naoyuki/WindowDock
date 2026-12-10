import Foundation

public enum KeyboardShortcutAction: String, CaseIterable, Codable, Hashable {
    case nextTab
    case previousTab
    case previousUsedTab
    case selectTab1
    case selectTab2
    case selectTab3
    case selectTab4
    case selectTab5
    case selectTab6
    case selectTab7
    case selectTab8
    case selectTab9
    case selectTab10
    case nextWorkspace
    case previousWorkspace
    case previousPane
    case nextPane
    case findWindow
    case newTab
    case addWindows
    case releaseTab
    case newWorkspace
    case closeWorkspace
    case minimizeWorkspace

    public var tabNumber: Int? {
        switch self {
        case .selectTab1: 1
        case .selectTab2: 2
        case .selectTab3: 3
        case .selectTab4: 4
        case .selectTab5: 5
        case .selectTab6: 6
        case .selectTab7: 7
        case .selectTab8: 8
        case .selectTab9: 9
        case .selectTab10: 10
        default: nil
        }
    }

    /// Control+Shift+1 to 9 and then 0 select the first numbered tabs.
    public static let numberedTabCount = allCases.compactMap(\.tabNumber).count

    /// The shortcut number of the numbered tab at `index`, or nil past the last one.
    public static func shortcutNumber(at index: Int) -> Int? {
        (0 ..< numberedTabCount).contains(index) ? index + 1 : nil
    }

    /// The digit key of a tab number: the tenth tab's key is 0.
    public static func shortcutKey(forTabNumber number: Int) -> String {
        String(number % 10)
    }

    public static let defaults: [Self: KeyboardShortcut] = [
        .nextTab: .init(keyCode: 48, modifiers: .control, characters: "\t"),
        .previousTab: .init(keyCode: 48, modifiers: [.control, .shift], characters: "\t"),
        .previousUsedTab: .init(keyCode: 51, modifiers: [.control, .shift], characters: "\u{8}"),
        .selectTab1: .init(keyCode: 18, modifiers: [.control, .shift], characters: "1"),
        .selectTab2: .init(keyCode: 19, modifiers: [.control, .shift], characters: "2"),
        .selectTab3: .init(keyCode: 20, modifiers: [.control, .shift], characters: "3"),
        .selectTab4: .init(keyCode: 21, modifiers: [.control, .shift], characters: "4"),
        .selectTab5: .init(keyCode: 23, modifiers: [.control, .shift], characters: "5"),
        .selectTab6: .init(keyCode: 22, modifiers: [.control, .shift], characters: "6"),
        .selectTab7: .init(keyCode: 26, modifiers: [.control, .shift], characters: "7"),
        .selectTab8: .init(keyCode: 28, modifiers: [.control, .shift], characters: "8"),
        .selectTab9: .init(keyCode: 25, modifiers: [.control, .shift], characters: "9"),
        .selectTab10: .init(keyCode: 29, modifiers: [.control, .shift], characters: "0"),
        .nextWorkspace: .init(keyCode: 48, modifiers: [.control, .option], characters: "\t"),
        .previousWorkspace: .init(keyCode: 48, modifiers: [.control, .option, .shift], characters: "\t"),
        .previousPane: .init(keyCode: 123, modifiers: [.control, .option, .command, .shift], characters: "\u{F702}"),
        .nextPane: .init(keyCode: 124, modifiers: [.control, .option, .command, .shift], characters: "\u{F703}"),
        .findWindow: .init(keyCode: 3, modifiers: .command, characters: "f"),
        .newTab: .init(keyCode: 17, modifiers: .command, characters: "t"),
        .addWindows: .init(keyCode: 31, modifiers: .command, characters: "o"),
        .releaseTab: .init(keyCode: 13, modifiers: .command, characters: "w"),
        .newWorkspace: .init(keyCode: 45, modifiers: .command, characters: "n"),
        .closeWorkspace: .init(keyCode: 13, modifiers: [.command, .shift], characters: "w"),
        .minimizeWorkspace: .init(keyCode: 46, modifiers: .command, characters: "m"),
    ]
}

public struct KeyboardShortcut: Codable, Equatable {
    public struct Modifiers: OptionSet, Codable, Equatable {
        public let rawValue: UInt8

        public init(rawValue: UInt8) { self.rawValue = rawValue }

        public static let command = Self(rawValue: 1 << 0)
        public static let control = Self(rawValue: 1 << 1)
        public static let option = Self(rawValue: 1 << 2)
        public static let shift = Self(rawValue: 1 << 3)
    }

    public var keyCode: UInt16
    public var modifiers: Modifiers
    public var characters: String

    public init(keyCode: UInt16, modifiers: Modifiers, characters: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.characters = characters
    }

    public func matches(keyCode: UInt16, modifiers: Modifiers) -> Bool {
        self.keyCode == keyCode && self.modifiers == modifiers
    }

    public var isValid: Bool {
        guard !modifiers.isEmpty else { return false }
        let command = modifiers.contains(.command)
        let option = modifiers.contains(.option)
        if command && keyCode == 12 { return false } // Command-Q
        if command && keyCode == 49 { return false } // Command-Space
        if command && keyCode == 43 { return false } // Command-Comma opens shortcut settings.
        if command && option && keyCode == 53 { return false } // Command-Option-Escape
        return true
    }
}

public struct KeyboardShortcutConfiguration: Codable, Equatable {
    public private(set) var bindings: [String: KeyboardShortcut]
    public private(set) var disabledActions: Set<String>
    public var revealTabBarWithControlShift: Bool
    /// Holding Control+Shift also spreads thumbnails of the other tabs over the workspace.
    public var showTabOverview: Bool
    /// Seconds Control+Shift is held before the thumbnails appear.
    public var tabOverviewDelay: Double {
        didSet { tabOverviewDelay = Self.clampedTabOverviewDelay(tabOverviewDelay) }
    }

    public static let defaultTabOverviewDelay = 0.4
    public static let tabOverviewDelayRange = 0.0 ... 3.0

    public init(
        bindings: [String: KeyboardShortcut] = [:], disabledActions: Set<String> = [],
        revealTabBarWithControlShift: Bool = true, showTabOverview: Bool = true,
        tabOverviewDelay: Double = Self.defaultTabOverviewDelay
    ) {
        self.bindings = bindings
        self.disabledActions = disabledActions
        self.revealTabBarWithControlShift = revealTabBarWithControlShift
        self.showTabOverview = showTabOverview
        self.tabOverviewDelay = Self.clampedTabOverviewDelay(tabOverviewDelay)
    }

    private static func clampedTabOverviewDelay(_ delay: Double) -> Double {
        guard delay.isFinite else { return defaultTabOverviewDelay }
        return min(max(delay, tabOverviewDelayRange.lowerBound), tabOverviewDelayRange.upperBound)
    }

    public static var defaults: Self {
        Self(bindings: Dictionary(uniqueKeysWithValues: KeyboardShortcutAction.defaults.map {
            ($0.key.rawValue, $0.value)
        }))
    }

    public func binding(for action: KeyboardShortcutAction) -> KeyboardShortcut? {
        guard !disabledActions.contains(action.rawValue) else { return nil }
        return bindings[action.rawValue]
    }

    public func storedBinding(for action: KeyboardShortcutAction) -> KeyboardShortcut? {
        bindings[action.rawValue]
    }

    public func conflictingAction(for shortcut: KeyboardShortcut, excluding action: KeyboardShortcutAction)
        -> KeyboardShortcutAction?
    {
        KeyboardShortcutAction.allCases.first {
            $0 != action && binding(for: $0).map {
                $0.matches(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers)
            } == true
        }
    }

    public mutating func set(_ shortcut: KeyboardShortcut, for action: KeyboardShortcutAction) {
        bindings[action.rawValue] = shortcut
        disabledActions.remove(action.rawValue)
    }

    public mutating func setEnabled(_ enabled: Bool, for action: KeyboardShortcutAction) {
        if enabled {
            disabledActions.remove(action.rawValue)
            if bindings[action.rawValue] == nil {
                bindings[action.rawValue] = KeyboardShortcutAction.defaults[action]
            }
        } else {
            disabledActions.insert(action.rawValue)
        }
    }

    public func matches(_ action: KeyboardShortcutAction, keyCode: UInt16, modifiers: KeyboardShortcut.Modifiers)
        -> Bool
    {
        binding(for: action)?.matches(keyCode: keyCode, modifiers: modifiers) == true
    }

    private enum CodingKeys: String, CodingKey {
        case bindings
        case disabledActions
        case revealTabBarWithControlShift
        case showTabOverview
        case tabOverviewDelay
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bindings = try container.decodeIfPresent([String: KeyboardShortcut].self, forKey: .bindings) ?? [:]
        disabledActions = try container.decodeIfPresent(Set<String>.self, forKey: .disabledActions) ?? []
        revealTabBarWithControlShift =
            try container.decodeIfPresent(Bool.self, forKey: .revealTabBarWithControlShift) ?? true
        showTabOverview = try container.decodeIfPresent(Bool.self, forKey: .showTabOverview) ?? true
        tabOverviewDelay = Self.clampedTabOverviewDelay(
            try container.decodeIfPresent(Double.self, forKey: .tabOverviewDelay) ?? Self.defaultTabOverviewDelay
        )
        var added = Set(KeyboardShortcutAction.defaults.keys.filter { bindings[$0.rawValue] == nil })
        // Control+Shift+0 selected the previously used tab before it became the tenth tab's shortcut.
        let previousUsedTab = KeyboardShortcutAction.previousUsedTab.rawValue
        if added.contains(.selectTab10),
           bindings[previousUsedTab]?.matches(keyCode: 29, modifiers: [.control, .shift]) == true
        {
            bindings[previousUsedTab] = nil
            added.insert(.previousUsedTab)
        }
        for action in KeyboardShortcutAction.allCases where added.contains(action) {
            guard let shortcut = KeyboardShortcutAction.defaults[action] else { continue }
            bindings[action.rawValue] = shortcut
            if conflictingAction(for: shortcut, excluding: action) != nil { disabledActions.insert(action.rawValue) }
        }
    }
}
