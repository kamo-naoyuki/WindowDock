import CoreGraphics

/// A straight stroke of a mouse gesture, in screen coordinates whose y axis points down, as in Quartz events.
public enum MouseGestureDirection: String, CaseIterable, Codable, Sendable {
    case left, right, up, down

    public var symbol: String {
        switch self {
        case .left: "←"
        case .right: "→"
        case .up: "↑"
        case .down: "↓"
        }
    }
}

/// Strokes that can be bound to an action: one or two, each in a different direction from the stroke before it.
public struct MouseGesture: Hashable, Codable, Sendable {
    public static let maximumStrokes = 2

    public let strokes: [MouseGestureDirection]

    public init?(_ strokes: [MouseGestureDirection]) {
        guard (1 ... Self.maximumStrokes).contains(strokes.count),
              zip(strokes, strokes.dropFirst()).allSatisfy({ $0 != $1 })
        else { return nil }
        self.strokes = strokes
    }

    /// Every gesture, single strokes first.
    public static let all: [MouseGesture] = {
        let directions = MouseGestureDirection.allCases
        let pairs = directions.flatMap { first in directions.filter { $0 != first }.map { [first, $0] } }
        return (directions.map { [$0] } + pairs).compactMap(MouseGesture.init)
    }()

    public var symbol: String { strokes.map(\.symbol).joined() }

    public init(from decoder: Decoder) throws {
        let strokes = try decoder.singleValueContainer().decode([MouseGestureDirection].self)
        guard let gesture = Self(strokes) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Invalid mouse gesture \(strokes)")
            )
        }
        self = gesture
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(strokes)
    }
}

/// What a finished mouse gesture can do. The order is the order of the settings.
public enum MouseGestureAction: String, CaseIterable, Codable, Sendable {
    case previousTab
    case nextTab
    case previousUsedTab
    case newTab
    case previousPane
    case nextPane
    case togglePanePin
    case toggleTabPin
    case splitPaneHorizontally
    case splitPaneVertically
    case unsplitPanes
    case previousWorkspace
    case nextWorkspace
    case findWindow
    case addWindows
    case releaseTab
    case maximizeWorkspace
    case minimizeWorkspace

    /// Whether the action concerns every workspace rather than the one the gesture was made over.
    public var isApplicationWide: Bool {
        switch self {
        case .previousWorkspace, .nextWorkspace, .findWindow: true
        default: false
        }
    }

    public static let defaults: [Self: MouseGesture] = [
        .previousTab: MouseGesture([.left])!,
        .nextTab: MouseGesture([.right])!,
        .previousUsedTab: MouseGesture([.up])!,
        .newTab: MouseGesture([.down])!,
        .previousWorkspace: MouseGesture([.up, .left])!,
        .nextWorkspace: MouseGesture([.up, .right])!,
    ]
}

/// Which gesture each action has. Like keyboard shortcuts, a turned-off action keeps its gesture.
public struct MouseGestureConfiguration: Codable, Equatable, Sendable {
    /// Gestures hold back right presses over workspaces, so they are off until turned on.
    public var isEnabled: Bool
    public private(set) var bindings: [String: MouseGesture]
    public private(set) var disabledActions: Set<String>

    public init(isEnabled: Bool = false, bindings: [String: MouseGesture] = [:], disabledActions: Set<String> = []) {
        self.isEnabled = isEnabled
        self.bindings = bindings
        self.disabledActions = disabledActions
    }

    public static var defaults: Self {
        let bindings = MouseGestureAction.defaults.map { ($0.key.rawValue, $0.value) }
        return Self(bindings: Dictionary(uniqueKeysWithValues: bindings))
    }

    public func gesture(for action: MouseGestureAction) -> MouseGesture? {
        guard !disabledActions.contains(action.rawValue) else { return nil }
        return bindings[action.rawValue]
    }

    public func storedGesture(for action: MouseGestureAction) -> MouseGesture? {
        bindings[action.rawValue]
    }

    /// The action for the strokes of a finished gesture, if any.
    public func action(for strokes: [MouseGestureDirection]) -> MouseGestureAction? {
        MouseGestureAction.allCases.first { gesture(for: $0)?.strokes == strokes }
    }

    public func conflictingAction(for gesture: MouseGesture, excluding action: MouseGestureAction)
        -> MouseGestureAction?
    {
        MouseGestureAction.allCases.first { $0 != action && self.gesture(for: $0) == gesture }
    }

    public mutating func set(_ gesture: MouseGesture, for action: MouseGestureAction) {
        bindings[action.rawValue] = gesture
        disabledActions.remove(action.rawValue)
    }

    /// Turning on an action keeps its gesture unless another action has taken it meanwhile; otherwise it gets its
    /// default gesture, or else the first one that no other action uses.
    public mutating func setEnabled(_ enabled: Bool, for action: MouseGestureAction) {
        guard enabled else {
            disabledActions.insert(action.rawValue)
            return
        }
        let current = self
        let free = { (gesture: MouseGesture) in current.conflictingAction(for: gesture, excluding: action) == nil }
        guard let gesture = bindings[action.rawValue].flatMap({ free($0) ? $0 : nil })
            ?? MouseGestureAction.defaults[action].flatMap({ free($0) ? $0 : nil })
            ?? MouseGesture.all.first(where: free)
        else { return }
        bindings[action.rawValue] = gesture
        disabledActions.remove(action.rawValue)
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case bindings
        case disabledActions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        bindings = try container.decodeIfPresent([String: MouseGesture].self, forKey: .bindings) ?? [:]
        disabledActions = try container.decodeIfPresent(Set<String>.self, forKey: .disabledActions) ?? []
        // Actions added since the settings were saved get their default gesture unless another action has it.
        for action in MouseGestureAction.allCases where bindings[action.rawValue] == nil {
            guard let gesture = MouseGestureAction.defaults[action] else { continue }
            if conflictingAction(for: gesture, excluding: action) != nil { disabledActions.insert(action.rawValue) }
            bindings[action.rawValue] = gesture
        }
    }
}

/// Splits the path of a held right button into strokes, like browser mouse-gesture extensions. A stroke is a move of
/// at least `strokeLength` points from where the previous one ended, in the direction of its longer axis; a press
/// released before its first stroke is a click.
public struct MouseGestureRecognizer: Sendable {
    public static let strokeLength: CGFloat = 24

    public private(set) var strokes: [MouseGestureDirection] = []
    private var anchor: CGPoint

    public init(start: CGPoint) {
        anchor = start
    }

    public var isClick: Bool { strokes.isEmpty }

    public mutating func move(to point: CGPoint) {
        let dx = point.x - anchor.x
        let dy = point.y - anchor.y
        guard max(abs(dx), abs(dy)) >= Self.strokeLength else { return }
        let direction: MouseGestureDirection =
            abs(dx) >= abs(dy) ? (dx < 0 ? .left : .right) : (dy < 0 ? .up : .down)
        if strokes.last != direction { strokes.append(direction) }
        anchor = point
    }
}
