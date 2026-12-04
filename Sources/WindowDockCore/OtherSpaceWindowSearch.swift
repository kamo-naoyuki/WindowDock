import CoreGraphics

/// Finds an app's windows on Spaces that aren't shown, which Accessibility leaves out of the app's window list.
/// Their elements can still be made from the app's process and an element number, so numbers are tried in order.
public enum OtherSpaceWindowSearch {
    /// The windows to look for: the app's windows that Accessibility didn't list and that are only on Spaces that
    /// aren't shown. Windows without a known Space, such as minimized ones, aren't looked for.
    public static func targets(
        windows: [CGWindowID], listed: Set<CGWindowID>, spaces: [CGWindowID: Set<UInt64>], shown: Set<UInt64>
    ) -> Set<CGWindowID> {
        Set(windows.filter { window in
            guard !listed.contains(window), let spaces = spaces[window], !spaces.isEmpty else { return false }
            return spaces.isDisjoint(with: shown)
        })
    }

    /// Tries element numbers from zero until every target is found, `limit` numbers were tried, or `isExpired`
    /// returns true. `window` returns the element with a number and its window, or nil when it isn't a window.
    public static func find<Element>(
        _ targets: Set<CGWindowID>, limit: UInt64, isExpired: () -> Bool,
        window: (UInt64) -> (element: Element, id: CGWindowID)?
    ) -> [Element] {
        var remaining = targets
        var found: [Element] = []
        var number: UInt64 = 0
        while !remaining.isEmpty, number < limit, !isExpired() {
            if let match = window(number), remaining.remove(match.id) != nil { found.append(match.element) }
            number += 1
        }
        return found
    }
}
