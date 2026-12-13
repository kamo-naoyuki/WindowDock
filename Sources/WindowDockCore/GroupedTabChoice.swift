/// When each tab was last used, as increasing stamps; a later stamp means more recently used.
public struct TabUseHistory<ID: Hashable> {
    private var stamps: [ID: Int] = [:]
    private var latest = 0

    public init() {}

    /// Marks `id` as used now, unless it already is the most recently used.
    public mutating func recordUse(_ id: ID) {
        guard stamps[id] != latest else { return }
        latest += 1
        stamps[id] = latest
    }

    public func lastUse(of id: ID) -> Int? { stamps[id] }

    /// Forgets tabs that are gone.
    public mutating func keep(only ids: Set<ID>) {
        stamps = stamps.filter { ids.contains($0.key) }
    }
}

/// Which of an app's grouped tabs its icon stands for, and so brings forward when clicked.
public enum GroupedTabChoice {
    public struct Tab<ID: Hashable> {
        public let id: ID
        public let selected: Bool
        public let displayed: Bool
        public let lastUse: Int?
        /// False for a window inside a combined tab: the chooser lists it, but it opens only with its combined tab.
        public let available: Bool

        public init(id: ID, selected: Bool, displayed: Bool, lastUse: Int?, available: Bool = true) {
            self.id = id
            self.selected = selected
            self.displayed = displayed
            self.lastUse = lastUse
            self.available = available
        }
    }

    /// The selected tab; otherwise the most recently used tab shown in a pane, otherwise the most recently used tab.
    /// Tabs never used count as the least recent, in tab order. Unavailable tabs are never chosen.
    public static func representative<ID>(of tabs: [Tab<ID>]) -> ID? {
        let tabs = tabs.filter(\.available)
        if let selected = tabs.first(where: \.selected) { return selected.id }
        let shown = tabs.filter(\.displayed)
        return (shown.isEmpty ? tabs : shown).enumerated().max { lhs, rhs in
            (lhs.element.lastUse ?? .min, -lhs.offset) < (rhs.element.lastUse ?? .min, -rhs.offset)
        }?.element.id
    }
}
