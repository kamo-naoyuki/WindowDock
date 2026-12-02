import CoreGraphics

public enum WorkspaceSnap {
    public static let edgeThreshold: CGFloat = 16

    public static func frame(
        at point: CGPoint, visibleFrame: CGRect, minimumSize: CGSize
    ) -> CGRect? {
        let halfWidth = visibleFrame.width / 2
        let left = CGRect(x: visibleFrame.minX, y: visibleFrame.minY, width: halfWidth, height: visibleFrame.height)
        let right = CGRect(
            x: visibleFrame.minX + halfWidth, y: visibleFrame.minY, width: visibleFrame.width - halfWidth,
            height: visibleFrame.height
        )

        let target: CGRect
        if point.y >= visibleFrame.maxY - edgeThreshold {
            target = visibleFrame
        } else if point.x <= visibleFrame.minX + edgeThreshold {
            target = left
        } else if point.x >= visibleFrame.maxX - edgeThreshold {
            target = right
        } else {
            return nil
        }

        guard target.width >= minimumSize.width, target.height >= minimumSize.height else { return nil }
        return target
    }

    /// How far from the visible frame's edges a tile can lie, as macOS leaves margins when tiled windows have them.
    public static let tileMargin: CGFloat = 20

    /// The workspace frame for a window that macOS tiled into `tile`, e.g. a half or quarter of the screen after the
    /// window was dropped on a screen edge: the tile, kept at least `minimumSize` and within `visibleFrame`. Nil when
    /// `tile` is not a tile of `visibleFrame`: inside it and against one of its left or right and top or bottom edges.
    public static func frame(forWindowTile tile: CGRect, visibleFrame: CGRect, minimumSize: CGSize) -> CGRect? {
        guard !tile.isNull, !tile.isInfinite, tile.width > 0, tile.height > 0,
              visibleFrame.insetBy(dx: -1, dy: -1).contains(tile),
              abs(tile.minX - visibleFrame.minX) <= tileMargin || abs(tile.maxX - visibleFrame.maxX) <= tileMargin,
              abs(tile.minY - visibleFrame.minY) <= tileMargin || abs(tile.maxY - visibleFrame.maxY) <= tileMargin
        else { return nil }
        let width = min(max(tile.width, minimumSize.width), visibleFrame.width)
        let height = min(max(tile.height, minimumSize.height), visibleFrame.height)
        return CGRect(
            x: min(max(tile.minX, visibleFrame.minX), visibleFrame.maxX - width),
            y: min(max(tile.minY, visibleFrame.minY), visibleFrame.maxY - height),
            width: width,
            height: height
        )
    }
}
