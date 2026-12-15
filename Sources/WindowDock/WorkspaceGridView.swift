import AppKit
import WindowDockCore

struct WorkspaceGridSize: Equatable {
    let columns: Int
    let rows: Int
    var cellCount: Int { columns * rows }
    var isValid: Bool {
        (1 ... PaneLayout.maximumDivisions).contains(columns) && (1 ... PaneLayout.maximumDivisions).contains(rows)
    }
    static let single = WorkspaceGridSize(columns: 1, rows: 1)
}

/// The share of a preset grid's width each column takes and of its height each row takes; nil means equal shares.
struct GridWeights: Equatable {
    var columns: [CGFloat]
    var rows: [CGFloat]

    func fits(_ size: WorkspaceGridSize) -> Bool {
        columns.count == size.columns && rows.count == size.rows
            && (columns + rows).allSatisfy { $0.isFinite && $0 >= 0 }
            && columns.reduce(0, +) > 0 && rows.reduce(0, +) > 0
    }
}

private final class WorkspaceGridCell: NSView {
    var onClick: (() -> Void)?
    var makeMenu: (() -> NSMenu?)?
    // The click that activates WindowDock must already hand focus to the pane's window.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }
}

private final class DividerEqualizationRequest: NSObject {
    enum Target {
        case custom(path: [Int])
        case grid(axis: PaneLayout.Axis)
    }

    let target: Target

    init(_ target: Target) {
        self.target = target
    }
}

final class WorkspaceGridView: NSView {
    private(set) var gridSize = WorkspaceGridSize.single
    private(set) var displayedGridSize: WorkspaceGridSize? = .single
    private(set) var customLayout: PaneLayout?
    private(set) var areas: [NSView] = []
    var onActivate: ((Int) -> Void)?
    var onGeometryChange: (() -> Void)?
    var onCustomLayoutChange: ((PaneLayout) -> Void)?
    /// Called when the user moves a preset grid's divider or equalizes its tracks.
    var onGridWeightsChange: ((GridWeights) -> Void)?
    var menuForPane: ((Int) -> NSMenu?)?
    private(set) var dividerThickness = PaneLayout.dividerThickness
    var equalizesOnDividerDoubleClick = true
    private var columnWeights: [CGFloat] = [1]
    private var rowWeights: [CGFloat] = [1]
    private var columnMinimums: [CGFloat] = [0]
    private var rowMinimums: [CGFloat] = [0]
    private var activeCell = 0
    private var switchTargetCell: Int?
    private var pinnedCells: Set<Int> = []
    private var lastBoundsSize = NSSize.zero
    private var layingOut = false
    private var paneMinimums: [Int: CGSize] = [:]
    private var nestedDividers: [PaneLayout.Divider] = []

    var paneLayout: PaneLayout {
        customLayout ?? .grid(columnWeights: columnWeights, rowWeights: rowWeights)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        rebuild()
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        rebuild()
    }

    /// Shows a preset grid with the given track shares, equal shares for nil.
    func setGrid(_ size: WorkspaceGridSize, activeCell: Int, weights: GridWeights? = nil) {
        guard size.isValid else { return }
        defer {
            let shares = weights.flatMap { $0.fits(size) ? $0 : nil }
            let columns = shares?.columns ?? Array(repeating: 1 / CGFloat(size.columns), count: size.columns)
            let rows = shares?.rows ?? Array(repeating: 1 / CGFloat(size.rows), count: size.rows)
            if columns != columnWeights || rows != rowWeights {
                columnWeights = columns
                rowWeights = rows
                layoutCells()
            }
        }
        if size != gridSize || customLayout != nil {
            gridSize = size
            customLayout = nil
            displayedGridSize = size
            paneMinimums = [:]
            nestedDividers = []
            columnWeights = Array(repeating: 1 / CGFloat(size.columns), count: size.columns)
            rowWeights = Array(repeating: 1 / CGFloat(size.rows), count: size.rows)
            columnMinimums = Array(repeating: 0, count: size.columns)
            rowMinimums = Array(repeating: 0, count: size.rows)
            rebuild()
        }
        setActiveCell(activeCell)
        layoutCells()
    }

    func setCustomLayout(_ layout: PaneLayout, activeCell: Int) {
        precondition(layout.isValid)
        let rebuildNeeded = customLayout == nil || layout.paneCount != areas.count
        customLayout = layout
        if rebuildNeeded {
            paneMinimums = [:]
            rebuild()
        }
        setActiveCell(activeCell)
        layoutCells()
    }

    func setActiveCell(_ index: Int) {
        activeCell = min(max(0, index), max(0, areas.count - 1))
        updatePaneIndicators()
    }

    func setDividerThickness(_ thickness: CGFloat) {
        guard thickness.isFinite, thickness >= 0, thickness != dividerThickness else { return }
        dividerThickness = thickness
        layoutCells()
    }

    func setPaneIndicators(switchTargetCell: Int?, pinnedCells: Set<Int>) {
        self.switchTargetCell = switchTargetCell
        self.pinnedCells = pinnedCells
        updatePaneIndicators()
    }

    private func updatePaneIndicators() {
        for (i, area) in areas.enumerated() {
            if pinnedCells.contains(i) {
                area.layer?.borderWidth = 2
                area.layer?.borderColor = NSColor.systemOrange.cgColor
            } else if i == switchTargetCell {
                area.layer?.borderWidth = 3
                area.layer?.borderColor = NSColor.controlAccentColor.cgColor
            } else if i == activeCell {
                area.layer?.borderWidth = 1
                area.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.55).cgColor
            } else {
                area.layer?.borderWidth = 0
            }
        }
    }

    private func rebuild() {
        areas.forEach { $0.removeFromSuperview() }
        areas = (0 ..< (customLayout?.paneCount ?? gridSize.cellCount)).map { index in
            let cell = WorkspaceGridCell()
            cell.wantsLayer = true
            // layoutCells() owns the frame. Expose it to Auto Layout for content pinned inside the cell.
            cell.translatesAutoresizingMaskIntoConstraints = true
            cell.onClick = { [weak self] in self?.onActivate?(index) }
            cell.makeMenu = { [weak self] in self?.menuForPane?(index) }
            addSubview(cell)
            return cell
        }
        setActiveCell(activeCell)
        needsLayout = true
    }

    private func lengths(_ weights: [CGFloat], minimums: [CGFloat], available: CGFloat) -> [CGFloat] {
        WindowGeometry.lengths(weights, minimums: minimums, available: available)
    }

    @discardableResult
    func fitMinimumSizes(_ sizes: [Int: CGSize]) -> Bool {
        if let customLayout {
            guard let minimum = customLayout.minimumSize(sizes, dividerThickness: dividerThickness),
                  minimum.width <= bounds.width, minimum.height <= bounds.height
            else { return false }
            paneMinimums = sizes
            layoutCells()
            return true
        }
        guard let (columns, rows) = WindowGeometry.trackMinimums(sizes, columns: gridSize.columns, rows: gridSize.rows)
        else { return false }
        let width = bounds.width - CGFloat(gridSize.columns - 1) * dividerThickness
        let height = bounds.height - CGFloat(gridSize.rows - 1) * dividerThickness
        guard columns.reduce(0, +) <= width, rows.reduce(0, +) <= height else { return false }
        columnMinimums = columns
        rowMinimums = rows
        layoutCells()
        return true
    }

    override func layout() {
        super.layout()
        layoutCells()
    }

    private func layoutCells() {
        guard !layingOut, areas.count == (customLayout?.paneCount ?? gridSize.cellCount) else { return }
        layingOut = true
        defer { layingOut = false }
        if let customLayout {
            guard
                let geometry = customLayout.geometry(
                    in: bounds, minimums: paneMinimums, dividerThickness: dividerThickness
                )
            else {
                assertionFailure("Invalid pane geometry")
                return
            }
            var changed = lastBoundsSize != bounds.size
            lastBoundsSize = bounds.size
            nestedDividers = geometry.dividers
            displayedGridSize = geometry.gridDimensions.map { WorkspaceGridSize(columns: $0.columns, rows: $0.rows) }
            for (area, frame) in zip(areas, geometry.panes) where area.frame != frame {
                area.frame = frame
                changed = true
            }
            if changed {
                window?.invalidateCursorRects(for: self)
                onGeometryChange?()
            }
            return
        }
        let widths = lengths(
            columnWeights, minimums: columnMinimums,
            available: max(0, bounds.width - CGFloat(gridSize.columns - 1) * dividerThickness)
        )
        let heights = lengths(
            rowWeights, minimums: rowMinimums,
            available: max(0, bounds.height - CGFloat(gridSize.rows - 1) * dividerThickness)
        )
        var y = bounds.maxY
        var changed = lastBoundsSize != bounds.size
        lastBoundsSize = bounds.size
        for row in 0 ..< gridSize.rows {
            y -= heights[row]
            var x = bounds.minX
            for column in 0 ..< gridSize.columns {
                let area = areas[row * gridSize.columns + column]
                let frame = NSRect(x: x, y: y, width: widths[column], height: heights[row])
                if area.frame != frame {
                    area.frame = frame
                    changed = true
                }
                x += widths[column] + dividerThickness
            }
            y -= dividerThickness
        }
        if changed {
            window?.invalidateCursorRects(for: self)
            onGeometryChange?()
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if customLayout != nil {
            for divider in nestedDividers {
                addCursorRect(divider.frame, cursor: divider.axis == .horizontal ? .resizeLeftRight : .resizeUpDown)
            }
            return
        }
        for column in 0 ..< (gridSize.columns - 1) {
            let edge = areas[column].frame.maxX
            addCursorRect(
                NSRect(x: edge, y: bounds.minY, width: dividerThickness, height: bounds.height),
                cursor: .resizeLeftRight
            )
        }
        for row in 0 ..< (gridSize.rows - 1) {
            let edge = areas[row * gridSize.columns].frame.minY
            addCursorRect(
                NSRect(x: bounds.minX, y: edge - dividerThickness, width: bounds.width, height: dividerThickness),
                cursor: .resizeUpDown
            )
        }
    }

    @discardableResult
    func resizePaneBoundary(at paneIndex: Int, edge: WorkspaceResizeEdges, by delta: CGFloat) -> Bool {
        guard delta.isFinite, areas.indices.contains(paneIndex) else { return false }
        if let customLayout {
            guard let geometry = customLayout.geometry(
                in: bounds, minimums: paneMinimums, dividerThickness: dividerThickness
            ), geometry.panes.indices.contains(paneIndex)
            else { return false }
            let pane = geometry.panes[paneIndex]
            guard let divider = geometry.dividers.first(where: { divider in
                // Independent splits can line up in different rows or columns.
                let frame = divider.frame
                switch divider.axis {
                case .horizontal:
                    guard frame.minY <= pane.midY, pane.midY <= frame.maxY else { return false }
                    return (edge == .left && abs(pane.minX - frame.maxX) <= 1)
                        || (edge == .right && abs(pane.maxX - frame.minX) <= 1)
                case .vertical:
                    guard frame.minX <= pane.midX, pane.midX <= frame.maxX else { return false }
                    return (edge == .top && abs(pane.maxY - frame.minY) <= 1)
                        || (edge == .bottom && abs(pane.minY - frame.maxY) <= 1)
                }
            }), let resized = customLayout.resizing(divider, by: delta)
            else { return false }
            self.customLayout = resized
            onCustomLayoutChange?(resized)
            layoutCells()
            return true
        }

        return resizeGridBoundary(at: paneIndex, edge: edge, by: delta)
    }

    private func resizeGridBoundary(at paneIndex: Int, edge: WorkspaceResizeEdges, by delta: CGFloat) -> Bool {
        let row = paneIndex / gridSize.columns
        let column = paneIndex % gridSize.columns
        if edge == .left || edge == .right {
            let divider = edge == .left ? column - 1 : column
            guard (0 ..< gridSize.columns - 1).contains(divider) else { return false }
            var widths = (0 ..< gridSize.columns).map { areas[$0].frame.width }
            let total = widths[divider] + widths[divider + 1]
            guard total >= columnMinimums[divider] + columnMinimums[divider + 1] else { return false }
            widths[divider] = min(
                max(widths[divider] + delta, columnMinimums[divider]),
                total - columnMinimums[divider + 1]
            )
            widths[divider + 1] = total - widths[divider]
            let sum = widths.reduce(0, +)
            guard sum > 0 else { return false }
            columnWeights = widths.map { $0 / sum }
        } else if edge == .top || edge == .bottom {
            let divider = edge == .bottom ? row : row - 1
            guard (0 ..< gridSize.rows - 1).contains(divider) else { return false }
            var heights = (0 ..< gridSize.rows).map { areas[$0 * gridSize.columns].frame.height }
            let total = heights[divider] + heights[divider + 1]
            guard total >= rowMinimums[divider] + rowMinimums[divider + 1] else { return false }
            heights[divider] = min(
                max(heights[divider] + delta, rowMinimums[divider]),
                total - rowMinimums[divider + 1]
            )
            heights[divider + 1] = total - heights[divider]
            let sum = heights.reduce(0, +)
            guard sum > 0 else { return false }
            rowWeights = heights.map { $0 / sum }
        } else {
            return false
        }
        layoutCells()
        reportGridWeights()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let customLayout {
            guard let divider = nestedDividers.first(where: { $0.frame.contains(point) }) else { return }
            if event.clickCount == 2, equalizesOnDividerDoubleClick {
                equalize(.custom(path: divider.path))
                return
            }
            while let next = NSApp.nextEvent(
                matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking,
                dequeue: true
            )
            {
                let current = convert(next.locationInWindow, from: nil)
                let delta = divider.axis == .horizontal ? current.x - point.x : point.y - current.y
                if let resized = customLayout.resizing(divider, by: delta) {
                    self.customLayout = resized
                    onCustomLayoutChange?(resized)
                    layoutCells()
                }
                if next.type == .leftMouseUp { break }
            }
            return
        }
        let column = (0 ..< (gridSize.columns - 1)).first {
            abs(point.x - (areas[$0].frame.maxX + dividerThickness / 2)) <= dividerThickness / 2
        }
        let row = (0 ..< (gridSize.rows - 1)).first {
            abs(point.y - (areas[$0 * gridSize.columns].frame.minY - dividerThickness / 2)) <= dividerThickness / 2
        }
        guard column != nil || row != nil else { return }
        if event.clickCount == 2, equalizesOnDividerDoubleClick {
            if column != nil { equalize(.grid(axis: .horizontal)) }
            if row != nil { equalize(.grid(axis: .vertical)) }
            return
        }
        let initialWidths = (0 ..< gridSize.columns).map { areas[$0].frame.width }
        let initialHeights = (0 ..< gridSize.rows).map { areas[$0 * gridSize.columns].frame.height }
        while let next = NSApp.nextEvent(
            matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true
        )
        {
            let current = convert(next.locationInWindow, from: nil)
            if let column {
                let total = initialWidths[column] + initialWidths[column + 1]
                if total >= columnMinimums[column] + columnMinimums[column + 1] {
                    let first = min(
                        max(initialWidths[column] + current.x - point.x, columnMinimums[column]),
                        total - columnMinimums[column + 1]
                    )
                    var sizes = initialWidths
                    sizes[column] = first
                    sizes[column + 1] = total - first
                    let sum = sizes.reduce(0, +)
                    if sum > 0 { columnWeights = sizes.map { $0 / sum } }
                }
            }
            if let row {
                let total = initialHeights[row] + initialHeights[row + 1]
                if total >= rowMinimums[row] + rowMinimums[row + 1] {
                    let first = min(
                        max(initialHeights[row] + point.y - current.y, rowMinimums[row]), total - rowMinimums[row + 1]
                    )
                    var sizes = initialHeights
                    sizes[row] = first
                    sizes[row + 1] = total - first
                    let sum = sizes.reduce(0, +)
                    if sum > 0 { rowWeights = sizes.map { $0 / sum } }
                }
            }
            layoutCells()
            reportGridWeights()
            if next.type == .leftMouseUp { break }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard let menu = dividerMenu(at: point) else { return super.menu(for: event) }
        return menu
    }

    private func dividerMenu(at point: NSPoint) -> NSMenu? {
        let menu = NSMenu()
        if let customLayout {
            guard let geometry = customLayout.geometry(
                in: bounds, minimums: paneMinimums, dividerThickness: dividerThickness
            ) else { return nil }
            for divider in geometry.dividers where divider.frame.contains(point) {
                let title = divider.axis == .horizontal
                    ? "左右の分割を均等にする" : "上下の分割を均等にする"
                let equalized = customLayout.equalizingSplit(atPath: divider.path)
                menu.addItem(equalizeMenuItem(
                    title: title, target: .custom(path: divider.path),
                    enabled: equalized != nil && equalized != customLayout
                ))
            }
        } else {
            for column in 0 ..< (gridSize.columns - 1) where
                abs(point.x - (areas[column].frame.maxX + dividerThickness / 2)) <= dividerThickness / 2
            {
                menu.addItem(equalizeMenuItem(
                    title: "列を均等にする", target: .grid(axis: .horizontal),
                    enabled: needsEqualizing(columnWeights)
                ))
            }
            for row in 0 ..< (gridSize.rows - 1) where
                abs(point.y - (areas[row * gridSize.columns].frame.minY - dividerThickness / 2))
                <= dividerThickness / 2
            {
                menu.addItem(equalizeMenuItem(
                    title: "行を均等にする", target: .grid(axis: .vertical),
                    enabled: needsEqualizing(rowWeights)
                ))
            }
        }
        return menu.items.isEmpty ? nil : menu
    }

    private func equalizeMenuItem(
        title: String, target: DividerEqualizationRequest.Target, enabled: Bool
    ) -> NSMenuItem {
        let item = NSMenuItem(
            title: L(title),
            action: enabled ? #selector(equalizeDivider(_:)) : nil,
            keyEquivalent: ""
        )
        item.target = self
        item.representedObject = DividerEqualizationRequest(target)
        item.isEnabled = enabled
        return item
    }

    private func reportGridWeights() {
        guard customLayout == nil else { return }
        onGridWeightsChange?(GridWeights(columns: columnWeights, rows: rowWeights))
    }

    private func needsEqualizing(_ weights: [CGFloat]) -> Bool {
        guard weights.count > 1, let smallest = weights.min(), let largest = weights.max() else { return false }
        return largest - smallest > 0.001
    }

    func canEqualizePane(at index: Int) -> Bool {
        guard areas.indices.contains(index) else { return false }
        if let customLayout {
            guard let equalized = customLayout.equalizingSplit(containingPaneAt: index) else { return false }
            return equalized != customLayout
        }
        return needsEqualizing(columnWeights) || needsEqualizing(rowWeights)
    }

    /// A tab in a preset grid shares its row and column tracks; a divider targets just one axis.
    @discardableResult
    func equalizeGrid(along axis: PaneLayout.Axis? = nil) -> Bool {
        guard customLayout == nil else { return false }
        let columns = axis != .vertical && needsEqualizing(columnWeights)
        let rows = axis != .horizontal && needsEqualizing(rowWeights)
        guard columns || rows else { return false }
        if columns { columnWeights = Array(repeating: 1 / CGFloat(gridSize.columns), count: gridSize.columns) }
        if rows { rowWeights = Array(repeating: 1 / CGFloat(gridSize.rows), count: gridSize.rows) }
        layoutCells()
        reportGridWeights()
        return true
    }

    @objc private func equalizeDivider(_ sender: NSMenuItem) {
        guard let request = sender.representedObject as? DividerEqualizationRequest else { return }
        equalize(request.target)
    }

    private func equalize(_ target: DividerEqualizationRequest.Target) {
        switch target {
        case .custom(let path):
            guard let customLayout,
                  let equalized = customLayout.equalizingSplit(atPath: path),
                  equalized != customLayout
            else { return }
            self.customLayout = equalized
            onCustomLayoutChange?(equalized)
            layoutCells()
        case .grid(let axis):
            equalizeGrid(along: axis)
        }
    }
}
