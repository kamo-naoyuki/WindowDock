import CoreGraphics
import Foundation

/// Ratios offered, typed, shown and snapped to for panes side by side.
public enum PaneRatio {
    /// The smallest share a typed ratio may give a pane.
    public static let minimumShare: CGFloat = 0.05
    /// How close a dragged divider must be to a round ratio to snap to it, in points.
    public static let snapDistance: CGFloat = 8

    /// The ratios offered for a split into `count` panes, equal shares among them.
    public static func presets(count: Int) -> [[CGFloat]] {
        switch count {
        case 2: [[30, 70], [1, 2], [1, 1], [2, 1], [70, 30]]
        case 3: [[1, 1, 1], [2, 1, 1], [1, 2, 1], [1, 1, 2]]
        case 4: [[1, 1, 1, 1], [2, 1, 1, 1], [1, 2, 2, 1], [1, 1, 1, 2]]
        default: []
        }
    }

    public static func title(_ ratio: [CGFloat]) -> String {
        ratio.map { String(Int($0.rounded())) }.joined(separator: " : ")
    }

    /// Whole percentages that add up to 100.
    public static func percentages(_ lengths: [CGFloat]) -> [Int] {
        guard let shares = shares(lengths) else { return lengths.map { _ in 0 } }
        var result = shares.map { Int(($0 * 100).rounded(.down)) }
        let byRemainder = shares.indices.sorted {
            let first = shares[$0] * 100 - CGFloat(result[$0]), second = shares[$1] * 100 - CGFloat(result[$1])
            return first == second ? $0 < $1 : first > second
        }
        for index in byRemainder.prefix(max(0, 100 - result.reduce(0, +))) { result[index] += 1 }
        return result
    }

    public static func matches(_ lengths: [CGFloat], _ ratio: [CGFloat]) -> Bool {
        guard lengths.count == ratio.count, let current = shares(lengths),
              let wanted = shares(ratio) else { return false }
        return zip(current, wanted).allSatisfy { abs($0 - $1) < 0.005 }
    }

    /// Whether every pane keeps its minimum when `available` is shared out by `ratio`.
    public static func fits(_ ratio: [CGFloat], available: CGFloat, minimums: [CGFloat]) -> Bool {
        guard ratio.count == minimums.count, let shares = shares(ratio) else { return false }
        return zip(shares, minimums).allSatisfy { $0 * available >= $1 - 0.5 }
    }

    /// Reads a ratio such as "50:30:20" or "2 1 1". Nil unless it has a usable share for each of `count` panes.
    public static func parse(_ text: String, count: Int) -> [CGFloat]? {
        // Full-width digits and colons are what a Japanese input method types.
        let normalized = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        let separators = CharacterSet(charactersIn: ":/,").union(.whitespacesAndNewlines)
        let parts = normalized.components(separatedBy: separators).filter { !$0.isEmpty }
        let values = parts.compactMap { Double($0).map { CGFloat($0) } }
        guard parts.count == count, values.count == count, values.allSatisfy({ $0.isFinite && $0 > 0 }),
              let shares = shares(values), shares.allSatisfy({ $0 >= minimumShare - 0.0001 })
        else { return nil }
        return values
    }

    /// The first pane's length after snapping the divider between two panes that share `total` to a round ratio.
    public static func snapped(first: CGFloat, total: CGFloat) -> CGFloat {
        guard first.isFinite, total.isFinite, total > 0 else { return first }
        let candidates = presets(count: 2).compactMap { shares($0)?.first }.map { $0 * total }
        guard let nearest = candidates.min(by: { abs($0 - first) < abs($1 - first) }),
              abs(nearest - first) <= snapDistance
        else { return first }
        return nearest
    }

    private static func shares(_ values: [CGFloat]) -> [CGFloat]? {
        let sum = values.reduce(0, +)
        guard sum.isFinite, sum > 0 else { return nil }
        return values.map { $0 / sum }
    }
}

extension PaneLayout {
    /// Panes, or groups of panes, lined up along one axis. Splitting a pane again along the same axis nests the
    /// splits, but they still look like one row or column, so nested ones count as a single run.
    public struct Tracks: Equatable {
        public var path: [Int]
        public var axis: Axis
        public var lengths: [CGFloat]
        public var minimums: [CGFloat]

        public init(path: [Int], axis: Axis, lengths: [CGFloat], minimums: [CGFloat]) {
            self.path = path
            self.axis = axis
            self.lengths = lengths
            self.minimums = minimums
        }
    }

    /// The nearest run along `axis` that contains the pane; nil when the pane is not split that way.
    public func tracks(
        containingPaneAt index: Int, axis: Axis, in bounds: CGRect, minimums: [Int: CGSize] = [:],
        dividerThickness: CGFloat = PaneLayout.dividerThickness
    ) -> Tracks? {
        guard index >= 0, index < paneCount,
              let panes = geometry(in: bounds, minimums: minimums, dividerThickness: dividerThickness)?.panes
        else { return nil }
        var node = self, offset = 0, path: [Int] = []
        var run: (node: PaneLayout, offset: Int, path: [Int])?
        var continuesRun = false
        while case .split(let direction, _, let children) = node {
            if direction == axis, !continuesRun { run = (node, offset, path) }
            continuesRun = direction == axis
            for (position, child) in children.enumerated() {
                if index < offset + child.paneCount {
                    node = child
                    path.append(position)
                    break
                }
                offset += child.paneCount
            }
        }
        guard let run else { return nil }
        var result = Tracks(path: run.path, axis: axis, lengths: [], minimums: [])
        var first = run.offset
        for track in run.node.runMembers(along: axis) {
            let frame = panes[first ..< first + track.paneCount].reduce(CGRect.null) { $0.union($1) }
            let minimum = track.minimumSize(minimums, offset: first, dividerThickness: dividerThickness)
            result.lengths.append(axis == .horizontal ? frame.width : frame.height)
            result.minimums.append(axis == .horizontal ? minimum.width : minimum.height)
            first += track.paneCount
        }
        return result
    }

    /// Shares a run's space out by `ratio`, keeping its members' minimums and every split outside or inside them.
    public func settingRatio(
        _ ratio: [CGFloat], of tracks: Tracks, dividerThickness: CGFloat = PaneLayout.dividerThickness
    ) -> PaneLayout? {
        guard ratio.count == tracks.lengths.count, ratio.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        let lengths = WindowGeometry.lengths(
            ratio, minimums: tracks.minimums, available: tracks.lengths.reduce(0, +)
        )
        guard lengths.reduce(0, +) > 0 else { return nil }
        return replacingNode(at: tracks.path) { node in
            guard node.runMembers(along: tracks.axis).count == lengths.count else { return nil }
            var remaining = lengths[...]
            return node.reweighted(along: tracks.axis, lengths: &remaining, dividerThickness: dividerThickness).layout
        }
    }

    private func runMembers(along axis: Axis) -> [PaneLayout] {
        guard case .split(axis, _, let children) = self else { return [self] }
        return children.flatMap { $0.runMembers(along: axis) }
    }

    private func reweighted(
        along axis: Axis, lengths: inout ArraySlice<CGFloat>, dividerThickness: CGFloat
    ) -> (layout: PaneLayout, length: CGFloat) {
        guard case .split(axis, _, let children) = self else { return (self, lengths.removeFirst()) }
        let results = children.map {
            $0.reweighted(along: axis, lengths: &lengths, dividerThickness: dividerThickness)
        }
        let weights = results.map(\.length)
        return (
            .split(axis: axis, weights: weights, children: results.map(\.layout)),
            weights.reduce(CGFloat(children.count - 1) * dividerThickness, +)
        )
    }

    private func replacingNode(at path: [Int], with replacement: (PaneLayout) -> PaneLayout?) -> PaneLayout? {
        guard let index = path.first else { return replacement(self) }
        guard case .split(let axis, let weights, var children) = self, children.indices.contains(index),
              let child = children[index].replacingNode(at: Array(path.dropFirst()), with: replacement)
        else { return nil }
        children[index] = child
        return .split(axis: axis, weights: weights, children: children)
    }
}
