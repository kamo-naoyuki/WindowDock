import AppKit
import WindowDockCore

let workspaceTabDragType = NSPasteboard.PasteboardType("local.windowdock.tab-move")

/// What other apps drag that a tab switches to when held over it, like Finder's spring-loaded folders.
private let workspaceTabSpringLoadedTypes: [NSPasteboard.PasteboardType] = [
    .fileURL, .URL, .string, .rtf, .rtfd, .html, .pdf, .png, .tiff, .color, .fileContents,
] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

enum TabOutsideDropAction: String, CaseIterable {
    case release
    case close
    case newWorkspace
    case nothing

    var title: String {
        switch self {
        case .release: L("タブを解除")
        case .close: L("ウィンドウを閉じる")
        case .newWorkspace: L("ワークスペースを作成")
        case .nothing: L("何もしない")
        }
    }
}

struct TabWheelGesture {
    private var switchedDuringGesture = false

    mutating func direction(deltaY: CGFloat, phase: NSEvent.Phase, momentumPhase: NSEvent.Phase) -> Int? {
        if phase.contains(.ended) || phase.contains(.cancelled) {
            switchedDuringGesture = false
            return nil
        }
        guard momentumPhase.isEmpty else { return nil }
        if phase.isEmpty {
            guard deltaY != 0 else { return nil }
            return deltaY > 0 ? -1 : 1
        }
        if phase.contains(.began) { switchedDuringGesture = false }
        guard !switchedDuringGesture, deltaY != 0 else { return nil }
        switchedDuringGesture = true
        return deltaY > 0 ? -1 : 1
    }
    /// The tab step for a scroll event, and whether the event is kept from the tab strip behind the tab.
    mutating func handle(deltaY: CGFloat, phase: NSEvent.Phase, momentumPhase: NSEvent.Phase)
        -> (direction: Int?, consumed: Bool) {
        let step = direction(deltaY: deltaY, phase: phase, momentumPhase: momentumPhase)
        // A trackpad or Magic Mouse gesture often begins without vertical movement. A scroll view that receives any of
        // its events takes over the rest of the gesture, so the tab strip would only bounce; keep them all.
        return (step, step != nil || !phase.isEmpty || !momentumPhase.isEmpty)
    }
}

struct TabHoverSwitchPolicy {
    private(set) var hoveredTabID: UUID?

    mutating func mouseEntered(_ id: UUID) {
        hoveredTabID = id
    }

    mutating func mouseExited(_ id: UUID) -> Bool {
        guard hoveredTabID == id else { return false }
        hoveredTabID = nil
        return true
    }

    func shouldSwitch(id: UUID, enabled: Bool, selectedID: UUID?, availableTabIDs: [UUID]) -> Bool {
        enabled && hoveredTabID == id && selectedID != id && availableTabIDs.contains(id)
    }
}

@MainActor
final class TabOutsideDropSettings: NSObject {
    private static let key = "tabOutsideDropAction"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var action: TabOutsideDropAction {
        guard let value = defaults.string(forKey: Self.key) else { return .release }
        guard let action = TabOutsideDropAction(rawValue: value) else {
            WindowAccess.logger.error("Invalid tab outside drop action: \(value, privacy: .public)")
            return .release
        }
        return action
    }

    func menu() -> NSMenu {
        let menu = NSMenu()
        for action in TabOutsideDropAction.allCases {
            let item = menu.addItem(withTitle: action.title, action: #selector(selectAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action.rawValue
            item.state = action == self.action ? .on : .off
        }
        return menu
    }

    @objc private func selectAction(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String, TabOutsideDropAction(rawValue: value) != nil else {
            WindowAccess.logger.error("Invalid tab outside drop menu selection")
            return
        }
        defaults.set(value, forKey: Self.key)
    }
}

extension NSDraggingInfo {
    fileprivate var tabDragScreenPoint: NSPoint? {
        draggingDestinationWindow?.convertPoint(toScreen: draggingLocation)
    }
}

private extension NSView {
    func trackTabHover() {
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
}

final class WorkspaceTabCloseButton: NSButton {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 5
        trackTabHover()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        alphaValue == 0 ? nil : super.hitTest(point)
    }

    override func mouseEntered(with event: NSEvent) {
        guard (superview as? WorkspaceTabGroup)?.isFloating != true else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.30).cgColor
        }
    }

    override func mouseExited(with event: NSEvent) {
        // The pointer may still be inside the tab; don't forward this button's exit to the group's responder.
        layer?.backgroundColor = nil
    }
}

final class WorkspaceTabGroup: NSStackView {
    var showsTitleHelp = true
    /// False for a chooser's unavailable window, which the pointer doesn't highlight.
    var highlightsOnHover = true
    var isFloating = false {
        didSet { if isFloating, hovered { clearHover() } }
    }
    var isTabPinned = false {
        didSet { if oldValue != isTabPinned { updateBackground() } }
    }
    /// The color of the tab's application; a pinned tab keeps only its orange border with it.
    var appColor: NSColor? {
        didSet { if oldValue != appColor { updateBackground() } }
    }
    private(set) var selected: Bool?
    private var hovered = false {
        didSet { if oldValue != hovered { updateBackground() } }
    }
    var isHovered: Bool { hovered }
    private var springLoadingHighlight: NSSpringLoadingHighlight = .none {
        didSet { if oldValue != springLoadingHighlight { updateBackground() } }
    }
    var acceptsTabDrop: ((NSPasteboard, NSButton?) -> Bool)?
    var updateTabDrop: ((NSPasteboard, NSButton?, NSPoint) -> Bool)?
    var performTabDrop: ((NSPasteboard, NSButton?, NSPoint) -> Bool)?
    var onScrollWheel: ((NSEvent) -> Bool)?
    var onHover: ((Bool) -> Void)?
    /// Selects the tab after a file or other content has been held over it.
    var onSpringLoad: (() -> Void)?
    private var springLoadTimer: Timer?
    private var springLoadPoint: NSPoint?
    private var springLoadedDuringDrag = false
    /// How far the pointer may drift while held over a tab, as a hand never keeps it perfectly still.
    private static let springLoadSlop: CGFloat = 6

    init(views: [NSView]) {
        super.init(frame: .zero)
        views.forEach(addArrangedSubview)
        registerForDraggedTypes([workspaceTabDragType] + workspaceTabSpringLoadedTypes)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([workspaceTabDragType] + workspaceTabSpringLoadedTypes)
    }

    func setSelectedAppearance(_ value: Bool) {
        if selected == nil {
            trackTabHover()
        }
        selected = value
        updateBackground()
    }

    func configureStatus(for item: WorkspaceTabItem) {
        setSelectedAppearance(item.selected)
        isTabPinned = item.tabPinned
        layer?.borderWidth = item.tabSwitchTarget ? 2 : (item.tabPinned ? 1.5 : item.displayed ? 1 : 0)
        layer?.borderColor = (item.tabPinned ? NSColor.systemOrange : NSColor.controlAccentColor)
            .withAlphaComponent(item.tabSwitchTarget ? 0.9 : 0.6).cgColor
    }

    func setHoveredAppearance(_ value: Bool) {
        hovered = value
    }

    func clearHover() {
        TabTitleHelp.shared.end(for: self)
        hovered = false
        onHover?(false)
    }

    override func mouseEntered(with event: NSEvent) {
        if !isFloating, highlightsOnHover {
            hovered = true
            if showsTitleHelp { TabTitleHelp.shared.begin(for: self) }
            onHover?(true)
        }
    }

    override func mouseExited(with event: NSEvent) {
        clearHover()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if hovered, window !== newWindow { TabTitleHelp.shared.end(for: self) }
        super.viewWillMove(toWindow: newWindow)
    }

    override func scrollWheel(with event: NSEvent) {
        if onScrollWheel?(event) == true { return }
        super.scrollWheel(with: event)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        guard let selected else { return } // Drop previews have their own appearance.
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let base: NSColor
            if let appColor {
                // The selected tab takes more of the color so it stands out among its application's tabs.
                base = selected ? NSColor.controlBackgroundColor.blended(withFraction: 0.4, of: appColor) ?? appColor
                    : appColor.withAlphaComponent(0.18)
            } else {
                let unpinned = selected ? NSColor.controlBackgroundColor
                    : NSColor.unemphasizedSelectedContentBackgroundColor.withAlphaComponent(0.35)
                base = isTabPinned ? unpinned.blended(withFraction: 0.16, of: .systemOrange) ?? unpinned : unpinned
            }
            let accent: CGFloat = switch springLoadingHighlight {
            case .emphasized: 0.35
            case .standard: 0.13
            default: hovered ? 0.13 : 0
            }
            let color = accent > 0 ? base.blended(withFraction: accent, of: .controlAccentColor) ?? base : base
            layer?.backgroundColor = color.cgColor
        }
    }

    /// The height of a row below the tab's button that holds the panda, when a vertical bar is too narrow for it beside
    /// the icon.
    var pandaRowHeight: CGFloat = 0 {
        didSet { if pandaRowHeight != oldValue { needsUpdateConstraints = true } }
    }

    private var aboveRowCentering: [NSLayoutConstraint] = []

    var pandaRow: NSRect? {
        guard pandaRowHeight > 0 else { return nil }
        return NSRect(x: bounds.minX, y: isFlipped ? bounds.maxY - pandaRowHeight : bounds.minY,
                      width: bounds.width, height: pandaRowHeight)
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if pandaRowHeight > 0 { needsUpdateConstraints = true }
    }

    override func updateConstraints() {
        NSLayoutConstraint.deactivate(aboveRowCentering)
        // The stack centers its views in the whole tab, so keep them above the panda's row.
        aboveRowCentering = pandaRowHeight > 0 ? arrangedSubviews.filter { $0.superview === self }.map {
            let centering = $0.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -pandaRowHeight / 2)
            centering.priority = .defaultLow + 250
            return centering
        } : []
        NSLayoutConstraint.activate(aboveRowCentering)
        super.updateConstraints()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if isFloating { return nil }
        let hit = super.hitTest(point)
        // The panda's row belongs to the tab's button, which can be clicked or dragged there too.
        guard hit === self, let row = pandaRow, row.contains(convert(point, from: superview)) else { return hit }
        return arrangedSubviews.first
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard acceptsTabDrop?(sender.draggingPasteboard, sender.draggingSource as? NSButton) == true,
              let screenPoint = sender.tabDragScreenPoint
        else {
            holdForSpringLoad(sender)
            return []
        }
        _ = updateTabDrop?(sender.draggingPasteboard, sender.draggingSource as? NSButton, screenPoint)
        return .move
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard acceptsTabDrop?(sender.draggingPasteboard, sender.draggingSource as? NSButton) == true,
              let screenPoint = sender.tabDragScreenPoint
        else {
            holdForSpringLoad(sender)
            return []
        }
        _ = updateTabDrop?(sender.draggingPasteboard, sender.draggingSource as? NSButton, screenPoint)
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        cancelSpringLoad()
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        cancelSpringLoad()
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        cancelSpringLoad()
        return acceptsTabDrop?(sender.draggingPasteboard, sender.draggingSource as? NSButton) == true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let screenPoint = sender.tabDragScreenPoint else { return false }
        return performTabDrop?(sender.draggingPasteboard, sender.draggingSource as? NSButton, screenPoint) == true
    }

    /// Selects the tab once content dragged from anywhere has rested over it for the system's spring-loading delay,
    /// as Finder opens a folder. AppKit's own spring-loading never reaches a workspace while another application,
    /// such as Finder, is active, so the tab times the hold itself and restarts it while the pointer keeps moving.
    func updateSpringLoad(at screenPoint: NSPoint, pasteboard: NSPasteboard) {
        guard let window,
              window.convertToScreen(convert(bounds, to: nil)).contains(screenPoint)
        else {
            cancelSpringLoad()
            return
        }
        holdForSpringLoad(at: screenPoint, pasteboard: pasteboard)
    }

    private func holdForSpringLoad(_ sender: NSDraggingInfo) {
        guard let point = sender.tabDragScreenPoint else {
            cancelSpringLoad()
            return
        }
        holdForSpringLoad(at: point, pasteboard: sender.draggingPasteboard)
    }

    private func holdForSpringLoad(at point: NSPoint, pasteboard: NSPasteboard) {
        guard onSpringLoad != nil, !isFloating, !springLoadedDuringDrag, selected == false,
              pasteboard.availableType(from: [workspaceTabDragType]) == nil,
              UserDefaults.standard.object(forKey: "com.apple.springing.enabled") as? Bool != false
        else { return }
        if springLoadTimer != nil, let held = springLoadPoint,
           hypot(point.x - held.x, point.y - held.y) <= Self.springLoadSlop
        {
            return
        }
        springLoadTimer?.invalidate()
        springLoadPoint = point
        springLoadingHighlight = .standard
        let delay = UserDefaults.standard.object(forKey: "com.apple.springing.delay") as? Double ?? 0.5
        springLoadTimer = scheduleSpringLoadTimer(after: min(max(delay, 0), 2)) { [weak self] in
            self?.springLoad()
        }
    }

    private func springLoad() {
        springLoadedDuringDrag = true
        springLoadingHighlight = .emphasized
        onSpringLoad?()
        // A short flash marks the switch, as a spring-loaded folder blinks.
        springLoadTimer = scheduleSpringLoadTimer(after: 0.15) { [weak self] in
            self?.springLoadTimer = nil
            self?.springLoadingHighlight = .none
        }
    }

    private func cancelSpringLoad() {
        springLoadTimer?.invalidate()
        springLoadTimer = nil
        springLoadPoint = nil
        springLoadedDuringDrag = false
        springLoadingHighlight = .none
    }

    /// Fires in every run loop mode, so a hold still counts while the workspace tracks something itself.
    private func scheduleSpringLoadTimer(
        after delay: TimeInterval,
        _ action: @escaping @MainActor () -> Void
    ) -> Timer {
        let timer = Timer(timeInterval: delay, repeats: false) { _ in
            MainActor.assumeIsolated { action() }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}

/// Keeps the title and image clear of indicators drawn over the button's trailing edge.
final class WorkspaceTabButtonCell: NSButtonCell {
    private static let combinedIconSide: CGFloat = 14
    private static let combinedIconGap: CGFloat = 3
    private static let underlaidIconSide: CGFloat = 20
    private static let fade = CGGradient(
        colorSpace: CGColorSpaceCreateDeviceGray(), colorComponents: [1, 1, 1, 0], locations: [0, 1], count: 2
    )!

    var trailingInset: CGFloat = 0
    var commonTitlePrefix = ""
    var titleLeadingText = ""
    /// The windows of a combined tab, whose title is their names joined.
    var combinedWindows: [(name: String, icon: NSImage?)] = []
    /// Draws the icons faintly under the start of the names instead of beside them, leaving the names more room.
    /// The button's own image is drawn here only while its `imagePosition` is `.noImage`.
    var underlaysIcons = false
    var underlaidIconOpacity = UnderlaidTabIconOpacitySettings.defaultLevel
    var showsPanda = false
    /// The panda naps below the button, in a row its vertical tab makes for it, instead of beside the icon.
    var pandaBelow = false
    static let pandaBelowGap: CGFloat = 2
    /// The pin badge's width at the trailing edge. The trailing inset leaves it out unless other indicators sit beside
    /// it, but the panda stays clear of it.
    var pinBadgeWidth: CGFloat = 0
    /// From a centered icon's middle to the panda beside it.
    private static let centeredIconPandaOffset: CGFloat = 12

    func pandaFrame(in bounds: NSRect) -> NSRect {
        let size = TabPanda.size
        if pandaBelow {
            let scale = min(1, bounds.width / size.width)
            let height = size.height * scale
            let y = controlView?.isFlipped == false ? bounds.minY - Self.pandaBelowGap - height
                : bounds.maxY + Self.pandaBelowGap
            return NSRect(x: bounds.minX, y: y, width: size.width * scale, height: height)
        }
        let x = imagePosition == .imageOnly ? bounds.midX - trailingInset / 2 + Self.centeredIconPandaOffset
            : bounds.minX + (image == nil ? 0 : 21)
        let room = bounds.maxX - max(trailingInset, pinBadgeWidth) - x
        let scale = min(1, bounds.height / size.height, max(0, room) / size.width)
        return NSRect(x: x, y: bounds.midY - size.height * scale / 2,
                      width: size.width * scale, height: size.height * scale)
    }

    /// The narrowest button that fits the whole panda beside its icon while the indicators take `inset` at the
    /// trailing edge.
    func pandaFittingWidth(trailingInset inset: CGFloat, centeredIcon: Bool) -> CGFloat {
        let clearance = max(inset, pinBadgeWidth)
        let panda = TabPanda.size.width
        guard centeredIcon else { return panda + clearance + WindowGeometry.minimumTabContentWidth }
        // The icon stays centered between the leading edge and the indicators, so the panda's side is mirrored.
        return 2 * (Self.centeredIconPandaOffset + panda + clearance) - inset
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        var frame = cellFrame
        frame.size.width = max(0, frame.width - trailingInset)
        if showsPanda && imagePosition != .imageOnly {
            if let image {
                let icon = NSRect(x: frame.minX + 1, y: frame.midY - 8, width: 16, height: 16)
                if underlaysIcons {
                    drawUnderlaidIcon(image, at: frame.minX, in: frame)
                } else {
                    super.drawImage(image, withFrame: icon, in: controlView)
                }
            }
            let titleX = pandaFrame(in: cellFrame).maxX + 2
            frame.size.width = max(0, frame.maxX - titleX)
            frame.origin.x = titleX
        } else if underlaysIcons, imagePosition == .noImage, let image {
            drawUnderlaidIcon(image, at: frame.minX + 1, in: frame)
        }
        if frame.width <= 0 { return }
        super.drawInterior(withFrame: frame, in: controlView)
    }

    func titleForDrawing(_ title: NSAttributedString) -> NSAttributedString {
        guard title.length > 0 else { return title }
        let styledTitle = NSMutableAttributedString(attributedString: title)
        styledTitle.addAttribute(
            .foregroundColor,
            value: isEnabled ? NSColor.labelColor : NSColor.disabledControlTextColor,
            range: NSRange(location: 0, length: title.length)
        )
        return styledTitle
    }

    private func drawUnderlaidIcon(_ icon: NSImage, at x: CGFloat, in frame: NSRect) {
        let side = min(Self.underlaidIconSide, frame.height)
        icon.draw(in: NSRect(x: x, y: frame.midY - side / 2, width: side, height: side), from: .zero,
                  operation: .sourceOver, fraction: underlaidIconOpacity, respectFlipped: true, hints: nil)
    }

    override func drawTitle(_ title: NSAttributedString, withFrame frame: NSRect, in controlView: NSView) -> NSRect {
        let title = titleForDrawing(title)
        if lineBreakMode == .byWordWrapping || lineBreakMode == .byCharWrapping {
            return drawWrappedTitle(title, in: frame, controlView: controlView)
        }
        guard !combinedWindows.isEmpty, title.length > 0,
              title.string == CombinedTabTitle.joined(combinedWindows.map(\.name))
        else { return drawSingleTitle(title, in: frame, controlView: controlView) }

        let attributes = title.attributes(at: 0, effectiveRange: nil)
        let names = combinedWindows.map { NSAttributedString(string: $0.name, attributes: attributes) }
        let separator = NSAttributedString(string: CombinedTabTitle.separator, attributes: attributes)
        let separatorWidth = ceil(separator.size().width)
        let side = Self.combinedIconSide
        let iconsWidth = underlaysIcons ? 0
            : CGFloat(combinedWindows.filter { $0.icon != nil }.count) * (side + Self.combinedIconGap)
        let textWidth = frame.width - iconsWidth - CGFloat(names.count - 1) * separatorWidth
        let widths = CombinedTabTitle.fittedWidths(names.map { ceil($0.size().width) }, available: textWidth)
        let bounds = controlView.bounds
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        // Underlaid icons are taller than the text.
        NSBezierPath(rect: underlaysIcons
            ? NSRect(x: frame.minX, y: bounds.minY, width: frame.width, height: bounds.height) : frame).addClip()
        var x = frame.minX
        func slot(_ width: CGFloat) -> NSRect {
            defer { x += width }
            return NSRect(x: x, y: frame.minY, width: width, height: frame.height)
        }
        for (index, window) in combinedWindows.enumerated() {
            if index > 0 {
                _ = super.drawTitle(separator, withFrame: slot(separatorWidth), in: controlView)
            }
            if let icon = window.icon, underlaysIcons {
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: NSRect(x: x, y: bounds.minY, width: widths[index], height: bounds.height)).addClip()
                drawUnderlaidIcon(icon, at: x, in: bounds)
                NSGraphicsContext.restoreGraphicsState()
            } else if let icon = window.icon {
                icon.draw(in: NSRect(x: x, y: frame.midY - side / 2, width: side, height: side), from: .zero,
                          operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                x += side + Self.combinedIconGap
            }
            _ = drawName(names[index], in: slot(widths[index]), controlView: controlView)
        }
        return NSRect(x: frame.minX, y: frame.minY, width: min(frame.width, x - frame.minX), height: frame.height)
    }

    /// Fills as many lines as the button is tall, centered, ending the last one with an ellipsis if the name needs more.
    private func drawWrappedTitle(_ title: NSAttributedString, in frame: NSRect, controlView: NSView) -> NSRect {
        let text = NSMutableAttributedString(attributedString: title)
        let style = (title.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?
            .mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        style.lineBreakMode = lineBreakMode
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        let measuring: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let needed = ceil(text.boundingRect(
            with: NSSize(width: frame.width, height: .greatestFiniteMagnitude), options: measuring
        ).height)
        let available = controlView.bounds.insetBy(dx: 0, dy: 2)
        let height = min(needed, available.height)
        let rect = NSRect(x: frame.minX, y: available.midY - height / 2, width: frame.width, height: height)
        text.draw(with: rect, options: measuring.union(.truncatesLastVisibleLine), context: nil)
        return rect
    }

    private func drawSingleTitle(_ title: NSAttributedString, in frame: NSRect, controlView: NSView) -> NSRect {
        guard !commonTitlePrefix.isEmpty, title.string.hasPrefix(titleLeadingText) else {
            return drawName(title, in: frame, controlView: controlView)
        }
        let leadingLength = titleLeadingText.utf16.count
        let leading = title.attributedSubstring(from: NSRange(location: 0, length: leadingLength))
        let name = title.attributedSubstring(from: NSRange(
            location: leadingLength,
            length: title.length - leadingLength
        ))
        guard name.length > 0 else { return drawName(title, in: frame, controlView: controlView) }
        let attributes = name.attributes(at: 0, effectiveRange: nil)
        let leadingWidth = leading.size().width
        let available = frame.width - leadingWidth
        let fitted = TabTitlePrefix.fittedTitle(name.string, prefix: commonTitlePrefix) {
            NSAttributedString(string: String($0), attributes: attributes).size().width <= available
        }
        guard fitted != name.string else { return drawName(title, in: frame, controlView: controlView) }
        let text = NSMutableAttributedString(attributedString: leading)
        text.append(name.attributedSubstring(from: NSRange(fitted.startIndex..., in: name.string)))
        let fadedWidth = NSAttributedString(string: String(fitted.prefix(2)), attributes: attributes).size().width
        return drawName(text, in: frame, controlView: controlView,
                        leadingFade: (offset: leadingWidth, width: fadedWidth))
    }

    private func drawName(
        _ name: NSAttributedString, in frame: NSRect, controlView: NSView,
        leadingFade: (offset: CGFloat, width: CGFloat)? = nil
    ) -> NSRect {
        let width = name.size().width
        guard width > frame.width || leadingFade != nil else {
            return super.drawTitle(name, withFrame: frame, in: controlView)
        }
        guard frame.width > 0, frame.height > 0,
              let context = NSGraphicsContext.current?.cgContext else { return .zero }
        if trailingInset > 0, frame.width < 10 { return .zero }
        // Mask only the text. The tab background, icons and overlaid indicators stay opaque.
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: frame)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        var fullFrame = frame
        fullFrame.size.width = ceil(width)
        _ = super.drawTitle(name, withFrame: fullFrame, in: controlView)
        context.setBlendMode(.destinationIn)
        if let leadingFade {
            let x = frame.minX + leadingFade.offset
            context.drawLinearGradient(Self.fade, start: CGPoint(x: x + leadingFade.width, y: frame.midY),
                                       end: CGPoint(x: x, y: frame.midY), options: [.drawsBeforeStartLocation])
        }
        if width > frame.width {
            context.drawLinearGradient(Self.fade, start: CGPoint(x: frame.maxX - min(6, frame.width), y: frame.midY),
                                       end: CGPoint(x: frame.maxX, y: frame.midY), options: [.drawsBeforeStartLocation])
        }
        context.endTransparencyLayer()
        return frame
    }
}

/// Draws over a tab without taking its clicks or drags.
private final class WorkspaceTabIndicatorView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class WorkspaceTabNumberBadge: NSView {
    var number: Int? {
        didSet { needsDisplay = true }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let number else { return }
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let text = KeyboardShortcutAction.shortcutKey(forTabNumber: number) as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        let size = text.size(withAttributes: attributes)
        text.draw(
            at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
            withAttributes: attributes
        )
    }
}

/// Tracks internal tab drags without requiring the destination to be the frontmost native window.
final class WorkspaceTabButton: NSButton {
    weak var chrome: WorkspaceChromeView?
    var onDragBegin: ((WorkspaceTabButton, String, NSPoint, NSImage) -> Void)?
    var onDragMove: ((NSPasteboard, NSPoint) -> Void)?
    var onDragEnd: ((NSPasteboard, NSPoint, Bool) -> Void)?
    var makeContextMenu: (() -> NSMenu)?
    var acceptsTabDrop: ((NSPasteboard, NSButton?) -> Bool)?
    var updateTabDrop: ((NSPasteboard, NSButton?, NSPoint) -> Bool)?
    var performTabDrop: ((NSPasteboard, NSButton?, NSPoint) -> Bool)?
    /// Shows a speaker at the trailing edge, like browser tabs playing audio.
    var showsAudioIndicator = false {
        didSet { if showsAudioIndicator != oldValue { updateIndicators() } }
    }
    var showsOtherSpaceIndicator = false {
        didSet { if showsOtherSpaceIndicator != oldValue { updateIndicators() } }
    }
    /// Whether the tab's pin badge covers the button's top trailing corner; the speaker moves clear of it.
    var hasPinBadge = false {
        didSet { if hasPinBadge != oldValue { updateIndicators() } }
    }
    private(set) var audioIndicator: NSImageView?
    private(set) var otherSpaceIndicator: NSImageView?
    private(set) var shortcutNumberBadge: WorkspaceTabNumberBadge?
    var shortcutNumber: Int? {
        didSet { if shortcutNumber != oldValue { updateIndicators() } }
    }

    var preferredIndicatorInset: CGFloat {
        indicatorInset(
            audioOrNumber: showsAudioIndicator || shortcutNumber != nil,
            otherSpace: showsOtherSpaceIndicator
        )
    }

    /// The narrowest button that fits the whole panda beside its icon, centered as in a grouped horizontal tab or
    /// leading.
    func pandaFittingWidth(centeredIcon: Bool) -> CGFloat {
        (cell as? WorkspaceTabButtonCell)?.pandaFittingWidth(trailingInset: preferredIndicatorInset,
                                                             centeredIcon: centeredIcon) ?? 0
    }

    /// The button, plus the panda's row below it in a narrow vertical tab.
    private var clickArea: NSRect {
        guard let group = superview as? WorkspaceTabGroup, let row = group.pandaRow else { return bounds }
        return bounds.union(convert(row, from: group))
    }

    func configureStatus(for item: WorkspaceTabItem) {
        font = .systemFont(ofSize: 12, weight: item.selected ? .semibold : .regular)
        setAccessibilityValue(
            (item.selected ? L("操作対象") : (item.displayed ? L("分割表示中") : L("未選択")))
                + (item.onOtherSpace ? " · " + L("別のデスクトップにあります") : "")
        )
        hasPinBadge = item.pinned
        showsAudioIndicator = item.playingAudio
        showsOtherSpaceIndicator = item.onOtherSpace
        shortcutNumber = item.shortcutNumber
    }

    private func indicatorInset(audioOrNumber: Bool, otherSpace: Bool) -> CGFloat {
        let pinWidth: CGFloat = hasPinBadge ? 14 : 0
        return audioOrNumber ? pinWidth + (otherSpace ? 18 : 0) + 20 : (otherSpace ? pinWidth + 20 : 0)
    }

    override class var cellClass: AnyClass? {
        get { WorkspaceTabButtonCell.self }
        set {}
    }

    override func setFrameSize(_ newSize: NSSize) {
        let resized = newSize != frame.size
        super.setFrameSize(newSize)
        updateIndicators()
        // During a close animation the stack can resize the button after the strip has already laid out.
        if resized, let cell = cell as? WorkspaceTabButtonCell, cell.showsPanda || cell.pandaBelow {
            chrome?.tabs.needsLayout = true
        }
    }

    private func updateIndicators() {
        let pinWidth: CGFloat = hasPinBadge ? 14 : 0
        let showsSpace = showsOtherSpaceIndicator && bounds.width >= 16
        let spaceWidth: CGFloat = showsSpace ? 18 : 0
        if showsSpace, otherSpaceIndicator == nil {
            let indicator = WorkspaceTabIndicatorView()
            indicator.image = NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: nil)
            indicator.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
            indicator.imageScaling = .scaleProportionallyDown
            indicator.contentTintColor = .secondaryLabelColor
            indicator.setAccessibilityElement(false)
            addSubview(indicator)
            otherSpaceIndicator = indicator
        }
        otherSpaceIndicator?.isHidden = !showsSpace
        let spaceSide: CGFloat = bounds.width < 32 + pinWidth ? 10 : 16
        otherSpaceIndicator?.frame = NSRect(x: max(0, bounds.maxX - pinWidth - spaceSide - 1),
                                            y: spaceSide == 10 ? 0 : (bounds.height - spaceSide) / 2,
                                            width: spaceSide, height: spaceSide)
        let showsNumber = shortcutNumber != nil && bounds.width >= 22 + pinWidth + spaceWidth
        // A narrow tab keeps its application icon instead.
        let visible = showsAudioIndicator && bounds.width >= 36 + pinWidth + spaceWidth
        if visible, audioIndicator == nil {
            let indicator = WorkspaceTabIndicatorView()
            indicator.image = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: nil)
            indicator.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
            indicator.imageScaling = .scaleProportionallyDown
            indicator.contentTintColor = .secondaryLabelColor
            indicator.setAccessibilityElement(false)
            addSubview(indicator)
            audioIndicator = indicator
        }
        audioIndicator?.isHidden = !visible
        let audioHeight: CGFloat = showsNumber ? 14 : 16
        let audioY = showsNumber ? 0 : (bounds.height - audioHeight) / 2
        audioIndicator?.frame = NSRect(
            x: bounds.maxX - pinWidth - spaceWidth - 17,
            y: audioY,
            width: 16,
            height: audioHeight
        )
        if showsNumber, shortcutNumberBadge == nil {
            let badge = WorkspaceTabNumberBadge()
            badge.setAccessibilityElement(false)
            addSubview(badge)
            shortcutNumberBadge = badge
        }
        shortcutNumberBadge?.number = shortcutNumber
        shortcutNumberBadge?.isHidden = !showsNumber
        shortcutNumberBadge?.frame = NSRect(x: bounds.maxX - pinWidth - spaceWidth - 17, y: bounds.maxY - 14,
                                            width: 14, height: 14)
        let inset = indicatorInset(audioOrNumber: visible || showsNumber, otherSpace: showsSpace)
        if let cell = cell as? WorkspaceTabButtonCell, cell.trailingInset != inset || cell.pinBadgeWidth != pinWidth {
            cell.trailingInset = inset
            cell.pinBadgeWidth = pinWidth
            needsDisplay = true
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        (superview as? WorkspaceTabGroup)?.clearHover()
        return makeContextMenu?()
    }

    // Like browser tabs, a tab of an inactive workspace can be chosen or dragged with the first click.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        let start = convert(event.locationInWindow, from: nil)
        guard let window else { return }
        let startScreen = window.convertPoint(toScreen: event.locationInWindow)
        highlight(true)
        while let next = NSApp.nextEvent(
            matching: [.leftMouseDragged, .leftMouseUp],
            until: .distantFuture, inMode: .eventTracking, dequeue: true
        ) {
            let screenPoint = tabScreenPoint(for: next)
            let point = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
            if next.type == .leftMouseDragged
                && hypot(screenPoint.x - startScreen.x, screenPoint.y - startScreen.y) >= 4
            {
                highlight(false)
                trackTabDrag(anchor: start, initialScreenPoint: screenPoint)
                return
            }
            if next.type == .leftMouseUp {
                highlight(false)
                if clickArea.contains(point) { performClick(nil) }
                return
            }
            highlight(clickArea.contains(point))
        }
        highlight(false)
    }

    private func tabScreenPoint(for event: NSEvent) -> NSPoint {
        if let location = event.cgEvent?.location, let screen = NSScreen.screens.first {
            return NSPoint(x: location.x, y: screen.frame.maxY - location.y)
        }
        return window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
    }

    private func trackTabDrag(anchor: NSPoint, initialScreenPoint: NSPoint) {
        let token = UUID().uuidString
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString(token, forType: workspaceTabDragType)
        let dragView = superview ?? self
        (dragView as? WorkspaceTabGroup)?.clearHover()
        let image = NSImage(size: dragView.bounds.size)
        if let bitmap = dragView.bitmapImageRepForCachingDisplay(in: dragView.bounds) {
            dragView.cacheDisplay(in: dragView.bounds, to: bitmap)
            image.addRepresentation(bitmap)
        } else {
            image.lockFocus()
            NSColor.controlAccentColor.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: dragView.bounds, xRadius: 5, yRadius: 5).fill()
            (title as NSString).draw(
                in: dragView.bounds.insetBy(dx: 5, dy: 5),
                withAttributes: [
                    .font: NSFont.systemFont(ofSize: 12),
                    .foregroundColor: NSColor.white,
                ]
            )
            image.unlockFocus()
        }
        onDragBegin?(self, token, anchor, image)
        var point = initialScreenPoint
        var cancelled = true
        onDragMove?(board, point)
        while true {
            guard
                let event = NSApp.nextEvent(
                    matching: [.leftMouseDragged, .leftMouseUp, .keyDown],
                    until: Date(timeIntervalSinceNow: 0.05), inMode: .eventTracking, dequeue: true
                )
            else {
                // Bringing a workspace forward activates another app, which must not leave the drag without its
                // mouse-up, so follow the pointer directly while no events arrive.
                let released = NSEvent.pressedMouseButtons & 1 == 0
                if released || NSEvent.mouseLocation != point {
                    point = NSEvent.mouseLocation
                    onDragMove?(board, point)
                }
                if released {
                    cancelled = false
                    break
                }
                continue
            }
            if event.type == .keyDown {
                if event.keyCode == 53 { break }
                continue
            }
            point = tabScreenPoint(for: event)
            onDragMove?(board, point)
            if event.type == .leftMouseUp {
                cancelled = false
                break
            }
        }
        onDragEnd?(board, point, cancelled)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard acceptsTabDrop?(sender.draggingPasteboard, sender.draggingSource as? NSButton) == true,
              let screenPoint = sender.tabDragScreenPoint
        else { return [] }
        _ = updateTabDrop?(sender.draggingPasteboard, sender.draggingSource as? NSButton, screenPoint)
        return .move
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard acceptsTabDrop?(sender.draggingPasteboard, sender.draggingSource as? NSButton) == true,
              let screenPoint = sender.tabDragScreenPoint
        else { return [] }
        _ = updateTabDrop?(sender.draggingPasteboard, sender.draggingSource as? NSButton, screenPoint)
        return .move
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        acceptsTabDrop?(sender.draggingPasteboard, sender.draggingSource as? NSButton) == true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let screenPoint = sender.tabDragScreenPoint else { return false }
        return performTabDrop?(sender.draggingPasteboard, sender.draggingSource as? NSButton, screenPoint) == true
    }

}

final class WorkspaceTabMoveItem {
    weak var button: NSButton?
    init(_ button: NSButton) { self.button = button }
}

/// Drop target laid over a pane while a tab is being dragged.
final class WorkspaceTabDropOverlay: NSView {
    weak var chrome: WorkspaceChromeView?
    let cellIndex: Int

    init(chrome: WorkspaceChromeView, cellIndex: Int, frame: NSRect) {
        self.chrome = chrome
        self.cellIndex = cellIndex
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        registerForDraggedTypes([workspaceTabDragType])
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.blended(withFraction: 0.3, of: .controlAccentColor)?.setFill()
        bounds.fill()
        let title = L("ここに移動 / 入れ替え") as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
        ]
        let size = title.size(withAttributes: attributes)
        title.draw(
            at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attributes
        )
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard
            chrome?.acceptsTabDrag(pasteboard: sender.draggingPasteboard, source: sender.draggingSource as? NSButton)
            == true,
            let screenPoint = sender.tabDragScreenPoint
        else { return [] }
        _ = chrome?.updateFloatingTab(
            pasteboard: sender.draggingPasteboard,
            source: sender.draggingSource as? NSButton,
            screenPoint: screenPoint
        )
        return .move
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard
            chrome?.acceptsTabDrag(pasteboard: sender.draggingPasteboard, source: sender.draggingSource as? NSButton)
            == true,
            let screenPoint = sender.tabDragScreenPoint
        else { return [] }
        _ = chrome?.updateFloatingTab(
            pasteboard: sender.draggingPasteboard,
            source: sender.draggingSource as? NSButton,
            screenPoint: screenPoint
        )
        return .move
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        chrome?.acceptsTabDrag(pasteboard: sender.draggingPasteboard, source: sender.draggingSource as? NSButton)
            == true
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        chrome?.dismissPaneDropOverlay(self)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        chrome?.performTabDrop(
            pasteboard: sender.draggingPasteboard, source: sender.draggingSource as? NSButton, cell: cellIndex
        ) == true
    }
}

/// Moves dragged tabs between workspaces. As with browser tabs, the workspace under the pointer comes to the front
/// with its windows, so the user sees where the tab will land instead of only an insertion line.
@MainActor
final class WorkspaceTabTransfer {
    private struct Drag {
        let source: WorkspaceController
        let id: UUID
        let token: String
        let button: NSButton
    }

    private let controllers: () -> [WorkspaceController]
    var orderedWindows: () -> [NSWindow] = { NSApp.orderedWindows }
    var reveal: (WorkspaceController) -> Void = { $0.reveal() }
    var onBegin: () -> Void = {}
    /// Called after a tab moved from the first workspace to the second.
    var onTransfer: (WorkspaceController, WorkspaceController) -> Void = { _, _ in }
    var outsideDropAction: () -> TabOutsideDropAction = { .release }
    /// Creates a workspace at the drop point, or where a new workspace normally appears.
    var createWorkspace: (NSPoint?) -> WorkspaceController? = { _ in nil }
    var discardWorkspace: (WorkspaceController) -> Void = { _ in }
    var onRelease: (WorkspaceController) -> Void = { _ in }

    private var drag: Drag?
    private var revealed: WorkspaceController?
    private var transferred = false

    init(controllers: @escaping () -> [WorkspaceController]) {
        self.controllers = controllers
    }

    var isActive: Bool { drag != nil }

    /// Routes the workspace's tab drags through this coordinator.
    func attach(_ controller: WorkspaceController) {
        controller.onTabDragBegin = { [weak self, weak controller] id, token, button in
            guard let self, let controller else { return }
            self.begin(from: controller, id: id, token: token, button: button)
        }
        controller.onTabDragMove = { [weak self] token, board, button, point in
            self?.move(token: token, pasteboard: board, button: button, at: point)
        }
        controller.acceptsExternalTab = { [weak self, weak controller] token, button in
            guard let self, let controller else { return false }
            return self.accepts(controller, token: token, button: button)
        }
        controller.onExternalTabDrop = { [weak self, weak controller] token, button, index, cell in
            guard let self, let controller else { return false }
            return self.drop(on: controller, token: token, button: button, index: index, cell: cell)
        }
        controller.onTabDragEnd = { [weak self] token, board, point, cancelled in
            self?.end(token: token, pasteboard: board, at: point, cancelled: cancelled)
        }
        // A workspace standing in for another on a different desktop is reached through that one.
        controller.tabSendDestinations = { [weak self, weak controller] in
            guard let self, let controller else { return [] }
            return self.controllers().filter { !$0.isSpaceMember && !controller.spaceGroup.contains($0) }
        }
        controller.onSendTab = { [weak self, weak controller] id, destination in
            guard let self, let controller else { return }
            self.send(id, from: controller, to: destination)
        }
    }

    /// Moves a tab chosen from its menu as dropping it would: onto `destination`, or a new workspace when nil.
    @discardableResult
    func send(_ id: UUID, from source: WorkspaceController, to destination: WorkspaceController?) -> Bool {
        if let destination {
            guard !source.spaceGroup.contains(destination), destination.acceptsWindowDrag else { return false }
            return transfer(id, from: source, to: destination)
        }
        guard let created = createWorkspace(nil) else { return failToCreateWorkspace(for: source) }
        if transfer(id, from: source, to: created) { return true }
        discardWorkspace(created)
        return false
    }

    private func transfer(
        _ id: UUID, from source: WorkspaceController, to destination: WorkspaceController,
        at index: Int? = nil, cell: Int? = nil
    ) -> Bool {
        guard source.session.transferWindow(id, to: destination.session, at: index, cell: cell) else { return false }
        if drag != nil {
            transferred = true
            revealed = destination
        }
        onTransfer(source, destination)
        reveal(destination)
        destination.makeKeyAfterReveal()
        return true
    }

    private func failToCreateWorkspace(for source: WorkspaceController) -> Bool {
        WindowAccess.logger.error("Could not create a workspace for the moved tab")
        source.showNotice(.attention(L("タブを移動できませんでした。移動先と対象ウィンドウを確認してください。")))
        return false
    }

    private func begin(from source: WorkspaceController, id: UUID, token: String, button: NSButton) {
        clear()
        onBegin()
        drag = Drag(source: source, id: id, token: token, button: button)
        revealed = source
    }

    private func move(token: String, pasteboard: NSPasteboard, button: NSButton, at point: NSPoint) {
        guard let drag, drag.token == token, drag.button === button else { return }
        let destination = self.destination(at: point, from: drag.source)
        let target = destination === drag.source ? nil : destination
        for controller in controllers() where controller !== target {
            controller.hideTabTransferTargets()
        }
        let visibleWorkspace = destination ?? (drag.source.window.frame.contains(point) ? drag.source : nil)
        if let visibleWorkspace, visibleWorkspace !== revealed {
            revealed = visibleWorkspace
            reveal(visibleWorkspace)
        }
        // Resolve overlaps before showing (and raising) any pane overlay.
        (destination ?? drag.source).previewTabTransfer(pasteboard: pasteboard, source: button, at: point)
    }

    private func accepts(_ controller: WorkspaceController, token: String, button: NSButton?) -> Bool {
        guard let drag else { return false }
        return !drag.source.spaceGroup.contains(controller) && drag.token == token && drag.button === button
    }

    private func drop(on destination: WorkspaceController, token: String, button: NSButton?, index: Int?, cell: Int?)
        -> Bool
    {
        guard let drag, accepts(destination, token: token, button: button) else { return false }
        // The source's floating tab must be gone before the transfer re-renders its tabs.
        hideTargets()
        return transfer(drag.id, from: drag.source, to: destination, at: index, cell: cell)
    }

    private func end(token: String, pasteboard: NSPasteboard, at point: NSPoint, cancelled: Bool) {
        guard let drag, drag.token == token else { return }
        if !cancelled, drag.source.acceptsWindowDrag {
            if let destination = self.destination(at: point, from: drag.source) {
                _ = destination.completeTabDrop(pasteboard: pasteboard, source: drag.button, at: point)
            } else if drag.source.session.tabIDs.contains(drag.id) {
                hideTargets()
                let action = outsideDropAction()
                switch action {
                case .release, .close:
                    if drag.source.session.remove(drag.id, closeWindow: action == .close),
                       !drag.source.session.tabIDs.contains(drag.id)
                    {
                        onRelease(drag.source)
                    }
                case .newWorkspace:
                    if let destination = createWorkspace(point) {
                        if !transfer(drag.id, from: drag.source, to: destination) { discardWorkspace(destination) }
                    } else {
                        _ = failToCreateWorkspace(for: drag.source)
                    }
                case .nothing:
                    break
                }
            }
        }
        // The tab stayed in its workspace, so bring that workspace back in front of those it passed over.
        let restoresSource = !transferred && revealed !== drag.source
        clear()
        if restoresSource { reveal(drag.source) }
    }

    func clear() {
        hideTargets()
        drag = nil
        revealed = nil
        transferred = false
    }

    private func hideTargets() {
        drag?.source.endTabTransferDrag()
        controllers().forEach { $0.hideTabTransferTargets() }
    }

    /// The workspace that receives the tab at `point`: the frontmost one there, as the user sees it.
    private func destination(at point: NSPoint, from source: WorkspaceController) -> WorkspaceController? {
        let controllers = controllers()
        var candidates: [WorkspaceController] = []
        var destinationsInFront: Int?
        for window in orderedWindows() {
            if window === source.window {
                destinationsInFront = candidates.count
            } else if let controller = controllers.first(where: {
                // The workspaces sharing the source's tabs already hold the tab, on other desktops.
                !source.spaceGroup.contains($0) && $0.window === window && $0.window.isOnActiveSpace
                    && $0.acceptsWindowDrag
            }) {
                candidates.append(controller)
            }
        }
        switch WorkspaceTabDragRoute.resolve(
            at: point, sourceFrame: source.window.frame, sourceTabRowContains: source.tabRowContains(point),
            sourceHasMultiplePanes: source.session.isSplit,
            destinationFrames: candidates.map { $0.window.frame }, destinationsInFront: destinationsInFront ?? 0
        ) {
        case .none: return nil
        case .source: return source
        case .transfer(let index): return candidates[index]
        }
    }
}
