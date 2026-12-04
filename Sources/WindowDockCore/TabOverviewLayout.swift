import CoreGraphics

public enum TabOverviewDirection: Sendable {
    case left, right, up, down
}

/// Arranges tab thumbnails in rows across an area, Mission Control style. Frames use a top-left origin and run in
/// reading order; the last row is centered.
public enum TabOverviewLayout {
    public static func frames(
        count: Int, in bounds: CGRect, aspectRatio: CGFloat = 16.0 / 10.0, spacing: CGFloat = 24,
        captionHeight: CGFloat = 24, maxItemWidth: CGFloat = 640
    ) -> [CGRect] {
        guard count > 0, bounds.width > 0, bounds.height > 0, aspectRatio > 0 else { return [] }
        var best: (columns: Int, width: CGFloat)?
        for columns in 1 ... count {
            let rows = (count + columns - 1) / columns
            let cellWidth = (bounds.width - spacing * CGFloat(columns + 1)) / CGFloat(columns)
            let cellHeight = (bounds.height - spacing * CGFloat(rows + 1)) / CGFloat(rows) - captionHeight
            let width = min(cellWidth, cellHeight * aspectRatio, maxItemWidth)
            if width > (best?.width ?? 0) { best = (columns, width) }
        }
        guard let best else { return [] }
        let width = best.width, height = width / aspectRatio
        let rows = (count + best.columns - 1) / best.columns
        let rowHeight = height + captionHeight
        let totalHeight = CGFloat(rows) * rowHeight + CGFloat(rows - 1) * spacing
        let top = bounds.minY + (bounds.height - totalHeight) / 2
        return (0 ..< count).map { index in
            let row = index / best.columns
            let itemsInRow = min(best.columns, count - row * best.columns)
            let rowWidth = CGFloat(itemsInRow) * width + CGFloat(itemsInRow - 1) * spacing
            let left = bounds.minX + (bounds.width - rowWidth) / 2
            return CGRect(
                x: left + CGFloat(index % best.columns) * (width + spacing),
                y: top + CGFloat(row) * (rowHeight + spacing),
                width: width, height: height
            )
        }
    }

    /// The thumbnail an arrow key moves to, among `frames` laid out by `frames(count:in:)`. Left and right follow
    /// reading order and wrap around; up and down go to the nearest thumbnail in the row above or below and stop at
    /// the edge. With none picked yet, right and down pick the tab after the current one, which is at `start`, and left
    /// and up the tab before it.
    public static func index(
        moving direction: TabOverviewDirection, from selected: Int?, frames: [CGRect], start: Int
    ) -> Int? {
        let count = frames.count
        guard count > 0 else { return nil }
        guard let selected, frames.indices.contains(selected) else {
            switch direction {
            case .right, .down: return (start % count + count) % count
            case .left, .up: return ((start - 1) % count + count) % count
            }
        }
        switch direction {
        case .right: return (selected + 1) % count
        case .left: return (selected - 1 + count) % count
        case .up, .down:
            let current = frames[selected]
            let rows = frames.map(\.minY).filter {
                direction == .up ? $0 < current.minY - 0.5 : $0 > current.minY + 0.5
            }
            guard let row = direction == .up ? rows.max() : rows.min() else { return selected }
            return frames.indices.filter { abs(frames[$0].minY - row) < 0.5 }
                .min { abs(frames[$0].midX - current.midX) < abs(frames[$1].midX - current.midX) } ?? selected
        }
    }
}
