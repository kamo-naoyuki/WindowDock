import CoreGraphics
import Foundation

public enum WindowGeometry {
    // AppKit uses a bottom-left origin; Accessibility uses the primary display's top-left.
    public static func accessibilityRect(from screenRect: CGRect, primaryScreenTop: CGFloat) -> CGRect {
        CGRect(
            x: screenRect.minX,
            y: primaryScreenTop - screenRect.maxY,
            width: screenRect.width,
            height: screenRect.height
        )
    }

    public static func screenRect(from accessibilityRect: CGRect, primaryScreenTop: CGFloat) -> CGRect {
        self.accessibilityRect(from: accessibilityRect, primaryScreenTop: primaryScreenTop)
    }

    public static func fits(_ actual: CGRect, requested: CGRect, tolerance: CGFloat = 3) -> Bool {
        abs(actual.minX - requested.minX) <= tolerance && abs(actual.minY - requested.minY) <= tolerance
            && abs(actual.width - requested.width) <= tolerance && abs(actual.height - requested.height) <= tolerance
    }

    /// Whether an AppKit-coordinate point is on a screen's menu bar. While the menu bar is hidden, it reserves no
    /// space, so only the top edge that reveals it counts.
    public static func menuBarContains(_ point: CGPoint, screenFrame: CGRect, visibleFrame: CGRect) -> Bool {
        let height = max(screenFrame.maxY - visibleFrame.maxY, 2)
        return point.x >= screenFrame.minX && point.x < screenFrame.maxX
            && point.y > screenFrame.maxY - height && point.y <= screenFrame.maxY
    }

    public static func confirmedCoverage(for frame: CGRect, renderedFrames: [CGRect]) -> CGRect? {
        renderedFrames.map { frame.intersection($0) }
            .filter { !$0.isNull && !$0.isEmpty }
            .max { $0.width * $0.height < $1.width * $1.height }
    }

    /// Where a saved workspace frame reopens: on the screen it overlaps most, or the first one when its display is
    /// gone, kept at least `minimumSize` and moved and shrunk to lie within that screen's visible frame.
    public static func restoredFrame(_ saved: CGRect, visibleFrames: [CGRect], minimumSize: CGSize) -> CGRect? {
        guard saved.width > 0, saved.height > 0,
              [saved.minX, saved.minY, saved.width, saved.height].allSatisfy(\.isFinite)
        else { return nil }
        func overlap(_ visible: CGRect) -> CGFloat {
            let shared = saved.intersection(visible)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        guard let best = visibleFrames.max(by: { overlap($0) < overlap($1) }) else { return nil }
        let visible = overlap(best) > 0 ? best : visibleFrames[0]
        let width = min(max(saved.width, minimumSize.width), visible.width)
        let height = min(max(saved.height, minimumSize.height), visible.height)
        return CGRect(
            x: min(max(saved.minX, visible.minX), visible.maxX - width),
            y: min(max(saved.minY, visible.minY), visible.maxY - height),
            width: width,
            height: height
        )
    }

    /// Frames are ordered front-to-back among eligible workspaces, not all application windows.
    public static func workspaceTabDropTarget(at point: CGPoint, orderedFrames: [CGRect]) -> Int? {
        orderedFrames.firstIndex { $0.contains(point) }
            ?? orderedFrames.firstIndex {
                let nearby = $0.insetBy(dx: -24, dy: -24)
                return point.x >= nearby.minX && point.x <= nearby.maxX && point.y >= nearby.minY
                    && point.y <= nearby.maxY
            }
    }

    /// Insertion index for a tab dropped at `x`; points scrolled out of view count as the visible strip's edge.
    public static func tabInsertionIndex(
        at x: CGFloat, tabFrames: [CGRect], visibleMinX: CGFloat, visibleMaxX: CGFloat
    ) -> Int {
        let x = min(max(x, visibleMinX), visibleMaxX)
        return tabFrames.firstIndex { x < $0.midX } ?? tabFrames.count
    }

    /// Leading x of the insertion line before tab `index` (or after the last tab), kept inside the visible strip.
    public static func tabInsertionLineX(
        index: Int, tabFrames: [CGRect], emptyX: CGFloat,
        visibleMinX: CGFloat, visibleMaxX: CGFloat, lineWidth: CGFloat
    ) -> CGFloat {
        let x = tabFrames.indices.contains(index) ? tabFrames[index].minX : tabFrames.last?.maxX ?? emptyX
        return min(max(visibleMinX, x), visibleMaxX - lineWidth)
    }

    public static let minimumTabContentWidth: CGFloat = 22
    public static let maximumTabContentWidth: CGFloat = 200
    /// Room for a 16-point icon and its margins when tabs show no titles.
    public static let iconOnlyTabContentWidth: CGFloat = 24

    /// Fill one row before opening a second. Beyond two full rows, scroll both together.
    /// `transient` is width a temporary control takes from the tabs: they shrink for it, but the rows stay the same.
    public static func horizontalTabRows(
        count: Int, available: CGFloat, chrome: CGFloat, spacing: CGFloat, wrap: Bool,
        maximumContent: CGFloat = maximumTabContentWidth, transient: CGFloat = 0
    ) -> (contentWidth: CGFloat, secondRow: Int?, viewport: CGFloat) {
        guard count > 0 else { return (0, nil, 0) }
        let capacity = max(1, Int((available + transient + spacing) / (minimumTabContentWidth + chrome + spacing)))
        let columns = wrap && count > capacity ? max(capacity, (count + 1) / 2) : count
        let fixed = chrome * CGFloat(columns) + spacing * CGFloat(columns - 1)
        let width = min(maximumContent, max(minimumTabContentWidth, (available - fixed) / CGFloat(columns)))
        return (width, columns < count ? columns : nil, min(available, fixed + CGFloat(columns) * width))
    }

    /// Carries a frame placed in one area over to another, keeping its place and share of the area. A move alone keeps
    /// the frame's size, so the window it describes only needs to be moved.
    public static func remap(_ frame: CGRect, from source: CGRect, to destination: CGRect) -> CGRect {
        guard source.size != destination.size, source.width > 0, source.height > 0 else {
            return frame.offsetBy(dx: destination.minX - source.minX, dy: destination.minY - source.minY)
        }
        let scaleX = destination.width / source.width
        let scaleY = destination.height / source.height
        let minX = (destination.minX + (frame.minX - source.minX) * scaleX).rounded()
        let minY = (destination.minY + (frame.minY - source.minY) * scaleY).rounded()
        let maxX = (destination.minX + (frame.maxX - source.minX) * scaleX).rounded()
        let maxY = (destination.minY + (frame.maxY - source.minY) * scaleY).rounded()
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Where a window that can't shrink below `minimum` waits in `frame`: at its own size, moved back inside `bounds`
    /// where it would stick out, and against the starting edges of `bounds` when it is larger.
    public static func frame(_ frame: CGRect, growingTo minimum: CGSize, inside bounds: CGRect) -> CGRect {
        let size = CGSize(width: max(frame.width, minimum.width), height: max(frame.height, minimum.height))
        guard size != frame.size, !bounds.isNull else { return frame }
        return CGRect(
            x: max(bounds.minX, min(frame.minX, bounds.maxX - size.width)),
            y: max(bounds.minY, min(frame.minY, bounds.maxY - size.height)),
            width: size.width, height: size.height
        )
    }

    // Water-fill proportional lengths around hard minimums without changing the saved ratios.
    public static func lengths(_ weights: [CGFloat], minimums: [CGFloat], available: CGFloat) -> [CGFloat] {
        guard available > 0 else { return Array(repeating: 0, count: weights.count) }
        let totalMinimum = minimums.reduce(0, +)
        if totalMinimum > available {
            return totalMinimum > 0 ? minimums.map { available * $0 / totalMinimum } : weights.map { available * $0 }
        }
        var result = Array(repeating: CGFloat(0), count: weights.count)
        var free = Set(weights.indices)
        var remaining = available
        while !free.isEmpty {
            let weightSum = free.reduce(CGFloat(0)) { $0 + weights[$1] }
            let count = CGFloat(free.count)
            let fixed = free.filter { index in
                let share = weightSum > 0 ? remaining * weights[index] / weightSum : remaining / count
                return share < minimums[index]
            }
            if fixed.isEmpty {
                for index in free {
                    result[index] = weightSum > 0 ? remaining * weights[index] / weightSum : remaining / count
                }
                break
            }
            for index in fixed {
                result[index] = minimums[index]
                remaining -= minimums[index]
                free.remove(index)
            }
        }
        return result
    }

    /// Per-column and per-row minimums needed by the windows in each cell, or nil if a size is invalid.
    public static func trackMinimums(
        _ sizes: [Int: CGSize], columns: Int, rows: Int
    ) -> (columns: [CGFloat], rows: [CGFloat])? {
        var columnMinimums = Array(repeating: CGFloat(0), count: columns)
        var rowMinimums = Array(repeating: CGFloat(0), count: rows)
        for (index, size) in sizes where index >= 0 && index < columns * rows {
            guard size.width.isFinite, size.height.isFinite, size.width >= 0, size.height >= 0 else { return nil }
            columnMinimums[index % columns] = max(columnMinimums[index % columns], size.width)
            rowMinimums[index / columns] = max(rowMinimums[index / columns], size.height)
        }
        return (columnMinimums, rowMinimums)
    }
}
