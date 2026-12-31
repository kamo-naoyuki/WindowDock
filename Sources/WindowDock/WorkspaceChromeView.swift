import AppKit
import QuartzCore
import WindowDockCore

enum WorkspaceNotice {
    case information(String)
    case attention(String)

    var text: String {
        switch self {
        case .information(let text), .attention(let text): return text
        }
    }

    var needsAttention: Bool {
        if case .attention = self { return true }
        return false
    }
}

enum WorkspaceSplitLayout {
    case sideBySide
    case stacked

    var primaryTitle: String { self == .sideBySide ? L("左") : L("上") }
    var secondaryTitle: String { self == .sideBySide ? L("右") : L("下") }
}

enum TabBarPosition: String, Codable, CaseIterable {
    case top, bottom, left, right

    var isVertical: Bool { self == .left || self == .right }

    var title: String {
        switch self {
        case .top: return L("上")
        case .bottom: return L("下")
        case .left: return L("左")
        case .right: return L("右")
        }
    }
}

/// An opacity chosen from a few levels and remembered as a whole percentage.
@MainActor
class OpacityLevelSettings: NSObject {
    private let key: String
    private let levels: [CGFloat]
    private let defaultLevel: CGFloat
    private let defaults: UserDefaults
    var onChange: ((CGFloat) -> Void)?

    init(key: String, levels: [CGFloat], defaultLevel: CGFloat, defaults: UserDefaults) {
        self.key = key
        self.levels = levels
        self.defaultLevel = defaultLevel
        self.defaults = defaults
    }

    var opacity: CGFloat {
        guard let value = defaults.object(forKey: key) else { return defaultLevel }
        guard let percent = value as? Int, let level = level(percent: percent) else {
            WindowAccess.logger
                .error("Invalid \(self.key, privacy: .public): \(String(describing: value), privacy: .public)")
            return defaultLevel
        }
        return level
    }

    func menu() -> NSMenu {
        let menu = NSMenu()
        let current = opacity
        for level in levels {
            let title = level == 1 ? L("不透明") : "\(Self.percent(level))%"
            let item = menu.addItem(withTitle: title, action: #selector(selectOpacity(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = Self.percent(level)
            item.state = level == current ? .on : .off
        }
        return menu
    }

    private static func percent(_ level: CGFloat) -> Int { Int((level * 100).rounded()) }

    private func level(percent: Int) -> CGFloat? { levels.first { Self.percent($0) == percent } }

    @objc private func selectOpacity(_ sender: NSMenuItem) {
        guard let percent = sender.representedObject as? Int, let level = level(percent: percent) else {
            WindowAccess.logger.error("Invalid \(self.key, privacy: .public) menu selection")
            return
        }
        defaults.set(percent, forKey: key)
        onChange?(level)
    }
}

/// How opaque the tab bar is; below opaque, it shows a blur of what is behind the workspace.
final class TabBarOpacitySettings: OpacityLevelSettings {
    /// Opaque first, then the lower levels offered.
    static let levels: [CGFloat] = [1, 0.8, 0.6, 0.4, 0.2]

    init(defaults: UserDefaults = .standard) {
        super.init(key: "tabBarOpacity", levels: Self.levels, defaultLevel: 1, defaults: defaults)
    }
}

/// How opaque the icons drawn behind tab names are.
final class UnderlaidTabIconOpacitySettings: OpacityLevelSettings {
    static let levels: [CGFloat] = [0.1, 0.2, 0.35, 0.5, 0.7]
    static let defaultLevel: CGFloat = 0.35

    init(defaults: UserDefaults = .standard) {
        super.init(key: "underlaidTabIconOpacity", levels: Self.levels, defaultLevel: Self.defaultLevel,
                   defaults: defaults)
    }
}

private final class WorkspaceEmptyLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The thin strip that marks the edge where the auto-hidden tab bar appears.
private final class WorkspaceAutoHideHandle: NSView {
    var isVertical = false { didSet { needsDisplay = true } }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        // Views don't clip to their bounds, so the dirty rect can cover the whole workspace and veil its apertures.
        dirtyRect.intersection(bounds).fill(using: .sourceOver)
        let length = min(40, isVertical ? bounds.height : bounds.width)
        let grip = isVertical
            ? NSRect(x: bounds.midX - 1.5, y: bounds.midY - length / 2, width: 3, height: length)
            : NSRect(x: bounds.midX - length / 2, y: bounds.midY - 1.5, width: length, height: 3)
        NSColor.secondaryLabelColor.setFill()
        NSBezierPath(roundedRect: grip, xRadius: 1.5, yRadius: 1.5).fill()
    }
}

/// Holds the close, minimize and zoom buttons at the leading end of the top tab bar.
private final class WorkspaceWindowButtonGroup: NSView {
    private(set) var pointerInside = false {
        didSet { subviews.forEach { $0.needsDisplay = true } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil
        ))
    }

    required init?(coder: NSCoder) { nil }
    override func mouseEntered(with event: NSEvent) { pointerInside = true }
    override func mouseExited(with event: NSEvent) { pointerInside = false }
    /// The bar can hide under the pointer without reporting the exit.
    func resetPointer() { pointerInside = false }
}

/// A close, minimize or zoom button for the revealed auto-hidden bar. AppKit's standard window buttons only take their
/// colors in a key title bar: in the bar they stay gray, looking disabled, until a click activates WindowDock.
private final class WorkspaceWindowButton: NSButton {
    let buttonType: NSWindow.ButtonType

    init(_ type: NSWindow.ButtonType, size: NSSize) {
        buttonType = type
        super.init(frame: NSRect(origin: .zero, size: size))
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        switch type {
        case .closeButton:
            setAccessibilityLabel(L("閉じる"))
            setAccessibilitySubrole(.closeButton)
        case .miniaturizeButton:
            setAccessibilityLabel(L("最小化"))
            setAccessibilitySubrole(.minimizeButton)
        default:
            setAccessibilityLabel(L("拡大/縮小"))
            setAccessibilitySubrole(.zoomButton)
        }
    }

    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize { frame.size }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let circle = bounds.insetBy(dx: 0.5, dy: 0.5)
        let fill: NSColor
        switch buttonType {
        case .closeButton: fill = NSColor(srgbRed: 1, green: 0.373, blue: 0.341, alpha: 1)
        case .miniaturizeButton: fill = NSColor(srgbRed: 0.996, green: 0.737, blue: 0.18, alpha: 1)
        default: fill = NSColor(srgbRed: 0.157, green: 0.784, blue: 0.251, alpha: 1)
        }
        let path = NSBezierPath(ovalIn: circle)
        (isEnabled ? fill : NSColor.tertiaryLabelColor).setFill()
        path.fill()
        if isHighlighted {
            NSColor.black.withAlphaComponent(0.2).setFill()
            path.fill()
        }
        NSColor.black.withAlphaComponent(0.15).setStroke()
        path.lineWidth = 0.5
        path.stroke()
        guard isEnabled, (superview as? WorkspaceWindowButtonGroup)?.pointerInside == true else { return }
        let glyph = NSBezierPath()
        let radius = circle.width * 0.24
        let center = NSPoint(x: circle.midX, y: circle.midY)
        switch buttonType {
        case .closeButton:
            glyph.move(to: NSPoint(x: center.x - radius, y: center.y - radius))
            glyph.line(to: NSPoint(x: center.x + radius, y: center.y + radius))
            glyph.move(to: NSPoint(x: center.x - radius, y: center.y + radius))
            glyph.line(to: NSPoint(x: center.x + radius, y: center.y - radius))
        case .miniaturizeButton:
            glyph.move(to: NSPoint(x: center.x - radius * 1.3, y: center.y))
            glyph.line(to: NSPoint(x: center.x + radius * 1.3, y: center.y))
        default:
            glyph.move(to: NSPoint(x: center.x - radius * 1.3, y: center.y))
            glyph.line(to: NSPoint(x: center.x + radius * 1.3, y: center.y))
            glyph.move(to: NSPoint(x: center.x, y: center.y - radius * 1.3))
            glyph.line(to: NSPoint(x: center.x, y: center.y + radius * 1.3))
        }
        glyph.lineWidth = 1.2
        glyph.lineCapStyle = .round
        NSColor.black.withAlphaComponent(0.55).setStroke()
        glyph.stroke()
    }
}

private final class WorkspaceToolbarPanel: NSPanel {
    var onMouseDown: ((NSEvent) -> Void)?

    // The workspace window stays key so that its focus handoff and the menu bar commands target it.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown { onMouseDown?(event) }
        super.sendEvent(event)
    }
}

/// Paints the auto-hidden tab bar like the regular one. Below opaque, its backdrop sits beneath the tabs rather than
/// around them, since a vibrant ancestor would gray them out.
private final class WorkspaceToolbarPanelBackground: NSView {
    weak var chrome: WorkspaceChromeView?
    private let backdrop = WorkspaceTabBarBackdrop()
    var opacity: CGFloat = 1 {
        didSet {
            backdrop.opacity = opacity
            needsDisplay = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        backdrop.frame = bounds
        addSubview(backdrop)
    }

    required init?(coder: NSCoder) { nil }

    /// Clicks on empty parts of the bar reach the workspace view when the bar is embedded; do the same here.
    override func mouseDown(with event: NSEvent) {
        chrome?.trackFrameChangeFromToolbar(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        (opacity < 1 ? NSColor.clear : .windowBackgroundColor).setFill()
        dirtyRect.fill(using: .copy)
    }
}

/// Shows a blur of what is behind the window under a tab bar that is not opaque. Down to `blurOnly` the bar's color
/// covers less and less of the blur; below it, the blur itself fades.
private final class WorkspaceTabBarBackdrop: NSView {
    private static let blurOnly: CGFloat = 0.6
    private let material = WorkspaceTabBarMaterial()
    private let tint = WorkspaceTabBarTint()
    var opacity: CGFloat = 1 {
        didSet { applyOpacity() }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        for view in [material, tint] {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        applyOpacity()
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func applyOpacity() {
        isHidden = opacity >= 1
        material.alphaValue = min(opacity / Self.blurOnly, 1)
        tint.alphaValue = max((opacity - Self.blurOnly) / (1 - Self.blurOnly), 0)
        tint.isHidden = tint.alphaValue <= 0
    }
}

/// Blurs what is behind the window under a tab bar that is not opaque.
private final class WorkspaceTabBarMaterial: NSVisualEffectView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .hudWindow
        blendingMode = .behindWindow
        // The workspace usually stays inactive while its windows are used.
        state = .active
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The tab bar's color over the blur. Outside the material, since its subviews become vibrant.
private final class WorkspaceTabBarTint: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        // Views don't clip to their bounds, so the dirty rect can reach beyond the bar.
        dirtyRect.intersection(bounds).fill()
    }
}

/// Redraws the workspace's resize grip over the tab bar's backdrop where the bar covers it.
private final class WorkspaceResizeGripMark: NSView {
    weak var chrome: WorkspaceChromeView?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let chrome else { return }
        WorkspaceBackgroundView.strokeResizeGrip(in: convert(chrome.bounds, from: chrome))
    }
}

private final class WorkspaceToolbarDragSpace: NSView {
    weak var chrome: WorkspaceChromeView?

    override func mouseDown(with event: NSEvent) {
        chrome?.trackFrameChangeFromToolbar(with: event)
    }
}

/// The tab bar's warning mark. Its message shows while the pointer rests on it, so a warning takes no room from the
/// panes and never resizes the windows in them.
final class WorkspaceNoticeMark: NSImageView {
    static let size: CGFloat = 22

    /// The warning shown on hover; nil hides the mark.
    var message: String? {
        didSet {
            setAccessibilityHelp(message)
            isHidden = message == nil
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: L("警告"))
        contentTintColor = .systemOrange
        imageScaling = .scaleProportionallyDown
        setAccessibilityLabel(L("警告"))
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil
        ))
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.size),
            heightAnchor.constraint(equalToConstant: Self.size),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) { TabTitleHelp.shared.begin(for: self, delay: 0) }
    override func mouseExited(with event: NSEvent) { TabTitleHelp.shared.end(for: self) }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        TabTitleHelp.shared.end(for: self)
    }
}

/// Draw over the native bezel without intercepting a click, tooltip, or accessibility hit on the control.
private final class WorkspaceControlHover: NSView {
    private var hovering = false { didSet { needsDisplay = true } }
    private var enabledObservation: NSKeyValueObservation?

    init(on button: NSButton) {
        super.init(frame: button.bounds)
        autoresizingMask = [.width, .height]
        setAccessibilityElement(false)
        button.addSubview(self)
        button.addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil
        ))
        enabledObservation = button.observe(\.isEnabled) { [weak self] _, _ in self?.needsDisplay = true }
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hovering = false
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering, (superview as? NSButton)?.isEnabled == true else { return }
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 5, yRadius: 5)
        NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
        shape.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.85).setStroke()
        shape.lineWidth = 1.5
        shape.stroke()
    }
}

/// The compact tab bar's trailing grip: hovering it shows the hidden controls, dragging it moves the workspace.
private final class WorkspaceCompactControlsHandle: NSView {
    weak var chrome: WorkspaceChromeView?
    var isVertical = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self,
            userInfo: nil
        ))
    }

    required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) {
        chrome?.updateCompactControlsHover(at: NSEvent.mouseLocation)
    }

    override func mouseDown(with event: NSEvent) {
        chrome?.trackFrameChangeFromToolbar(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.secondaryLabelColor.setFill()
        for offset in [-4.0, 0, 4] {
            let center = isVertical ? NSPoint(x: bounds.midX + offset, y: bounds.midY)
                : NSPoint(x: bounds.midX, y: bounds.midY + offset)
            NSBezierPath(ovalIn: NSRect(x: center.x - 1.25, y: center.y - 1.25, width: 2.5, height: 2.5)).fill()
        }
    }
}

/// Holds the compact tab bar's controls above the tabs while they are shown.
private final class WorkspaceCompactControlsTray: NSView {
    weak var chrome: WorkspaceChromeView?
    let stack = NSStackView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 2, left: 4, bottom: 2, right: 4)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func mouseDown(with event: NSEvent) {
        chrome?.trackFrameChangeFromToolbar(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        NSColor.windowBackgroundColor.setFill()
        path.fill()
        NSColor.separatorColor.setStroke()
        path.stroke()
    }
}

/// Sizes of the tab bar; the compact tab bar trims the tabs' height and padding.
private struct TabBarMetrics {
    let tabHeight: CGFloat
    let titleHeight: CGFloat
    let leadingInset: CGFloat
    let trailingInset: CGFloat
    let titleSpacing: CGFloat
    let toolbarSpacing: CGFloat
    let toolbarInset: CGFloat
    static let closeWidth: CGFloat = 18
    func chromeWidth(showsClose: Bool) -> CGFloat {
        leadingInset + trailingInset + (showsClose ? titleSpacing + Self.closeWidth : 0)
    }

    static let regular = TabBarMetrics(
        tabHeight: 32, titleHeight: 28, leadingInset: 8, trailingInset: 4, titleSpacing: 4, toolbarSpacing: 4,
        toolbarInset: 6
    )
    static let compact = TabBarMetrics(
        tabHeight: 26, titleHeight: 22, leadingInset: 4, trailingInset: 2, titleSpacing: 2, toolbarSpacing: 2,
        toolbarInset: 2
    )
}

struct TabReleaseRequest: Equatable {
    let ids: [UUID]
    let closeWindows: Bool
}

private struct TabPinRequest {
    let id: UUID
    let pinned: Bool
}

enum WorkspaceTabIconGroup: Hashable {
    case application(String)
    case combinedLayouts
}

struct WorkspaceTabItem {
    let id: UUID
    var title: String
    var toolTip: String?
    var icon: NSImage?
    var selected: Bool
    var displayed = false
    var pinned = false
    var tabPinned = false
    var tabSwitchTarget = false
    var shortcutNumber: Int? = nil
    var hasManagedWindow = false
    var hasCustomName = false
    var applicationID: String?
    var titleLeadingText = ""
    var playingAudio = false
    var onOtherSpace = false
    /// When the tab was last selected (`WindowSession.lastUse(ofTabEntry:)`); later is more recent.
    var lastUse: Int?
    /// A combined tab: it shows a remembered pane state, so its tab only reorders when dragged.
    var paneGroup = false
    /// The windows of a combined tab, each shown as its icon and a name shortened to keep every window visible.
    var combinedWindows: [(name: String, icon: NSImage?)] = []
    /// A window of a combined tab, listed dimmed in its application's chooser: it opens only with its combined tab.
    var inCombinedTab = false
    /// A combined tab's windows as their applications' choosers list them.
    var combinedMembers: [WorkspaceTabItem] = []

    var iconGroup: WorkspaceTabIconGroup? {
        guard !tabPinned else { return nil }
        if paneGroup { return .combinedLayouts }
        return hasManagedWindow ? applicationID.map(WorkspaceTabIconGroup.application) : nil
    }
}

final class WorkspaceChromeView: WorkspaceBackgroundView, NSMenuDelegate {
    let tabs = WorkspaceTabStrip()
    var showsTabPanda: Bool {
        get { tabs.panda != nil }
        set {
            guard showsTabPanda != newValue else { return }
            endTabDrag()
            endCloseSizing()
            tabs.panda = newValue ? TabPanda() : nil
            reconfigureTabs()
            updateTabWidths()
            needsLayout = true
            layoutSubtreeIfNeeded()
            if let selected = tabSizing.first(where: { tabItems[$0.id]?.selected == true }) {
                revealTab(selected.view)
            }
        }
    }
    var wrapsCrowdedTabs = false {
        didSet {
            if wrapsCrowdedTabs != oldValue {
                endTabDrag()
                endCloseSizing()
                updateTabWidths()
                needsLayout = true
            }
        }
    }
    /// Shows only each tab's icon. The window name stays in the tab's tooltip and accessibility label.
    var showsTabIconsOnly = false {
        didSet { if showsTabIconsOnly != oldValue { refreshTabAppearance() } }
    }
    var groupsTabsByApp = false {
        didSet {
            guard groupsTabsByApp != oldValue else { return }
            refreshApplicationTabGroups()
        }
    }
    var shortensCommonTabPrefixes = true {
        didSet { if shortensCommonTabPrefixes != oldValue { updateTitlePrefixes() } }
    }
    /// Draws each titled tab's icon faintly under the start of its name, leaving the name the icon's width.
    var underlaysTabIcons = false {
        didSet { if underlaysTabIcons != oldValue { reconfigureTabs() } }
    }
    var underlaidTabIconOpacity = UnderlaidTabIconOpacitySettings.defaultLevel {
        didSet { if underlaidTabIconOpacity != oldValue { reconfigureTabs() } }
    }
    private var chooserIconUnderlay: CGFloat? { underlaysTabIcons ? underlaidTabIconOpacity : nil }
    /// Shows titled tabs without icons, leaving the names the icons' room; pinned and icon-only tabs keep theirs.
    var hidesTabIcons = false {
        didSet {
            guard hidesTabIcons != oldValue else { return }
            reconfigureTabs()
            // A combined tab draws its windows' icons itself, without changing the button.
            for tab in tabSizing { tab.select.needsDisplay = true }
        }
    }
    /// Tints each tab with a color of its application, shared by all of the application's tabs.
    var colorsTabsByApp = false {
        didSet { if colorsTabsByApp != oldValue { updateAppColors() } }
    }
    var tabAppColorStyle = TabAppColorStyle.icon {
        didSet { if tabAppColorStyle != oldValue { updateAppColors() } }
    }
    static let appColors: [NSColor] = [
        .systemBlue, .systemGreen, .systemPurple, .systemPink, .systemYellow, .systemRed, .systemTeal, .systemBrown,
    ]
    /// Palette colors of the applications colored from the palette.
    private var appColorIndices: [String: Int] = [:]
    /// Tints from application icons; nil for an icon without a main color.
    private var appIconColors: [String: NSColor?] = [:]
    var showsCloseButtonOnActiveTab = false {
        didSet {
            if showsCloseButtonOnActiveTab != oldValue {
                for tab in tabSizing { updateCloseButton(tab) }
                appTabChooser?.closeOnActiveTab = showsCloseButtonOnActiveTab
                layoutSubtreeIfNeeded()
            }
        }
    }
    /// Tighter tabs without the workspace name; the controls after the tabs appear from a handle at the end.
    var compactTabBar = false {
        didSet { if compactTabBar != oldValue { applyCompactTabBar() } }
    }
    /// Below 1, the tab bar shows a blur of what is behind the workspace under the tabs; the panes stay opaque.
    var tabBarOpacity: CGFloat = 1 {
        didSet { if tabBarOpacity != oldValue { applyTabBarOpacity() } }
    }
    let stage = WorkspaceGridView(frame: .zero)
    var gridSize: WorkspaceGridSize { stage.gridSize }
    var gridAreas: [NSView] { stage.areas }
    /// With a single pane, dropping a tab onto it cannot change the layout, so the whole workspace acts as the tab bar.
    private var hasSinglePane: Bool { gridAreas.count <= 1 }
    var onGridChange: ((WorkspaceGridSize) -> Void)?
    var splitRestriction: ((Int, PaneLayout.Axis) -> PaneSplitRestriction?)?
    var onSplitPane: ((Int, PaneLayout.Axis) -> Void)?
    var onEqualizePane: ((Int) -> Void)?
    var onClosePane: ((Int) -> Void)?
    var isPanePinned: ((Int) -> Bool)?
    var onTogglePanePin: ((Int) -> Void)?
    var paneForTab: ((Int) -> Int?)?
    /// Menu items for automatically collecting the app of the tab at an index.
    var autoGroupMenuItems: ((Int) -> [NSMenuItem])?
    var sendTabMenuItem: ((Int) -> NSMenuItem?)?
    var onSetTabPinned: ((UUID, Bool) -> Void)?
    var onSelectTab: ((UUID) -> Void)?
    var onRenameTab: ((UUID) -> Void)?
    var onResetTabName: ((UUID) -> Void)?
    var onActivateCell: ((Int) -> Void)?
    var onTabScroll: ((Int) -> Void)?
    var onTabHover: ((UUID, Bool) -> Void)?
    var onPaneLayoutChange: (() -> Void)?
    var onMoveTab: ((Int, Int) -> Void)?
    /// Whether a tab can be put into a pane; one whose window is on another desktop would leave the pane empty.
    var canPlaceTabInPane: ((UUID) -> Bool)?
    var onReorderTabs: (([Int]) -> Void)?
    /// Whether a tab's × button closes its window instead of only releasing the tab.
    var closesWindowsOnRelease = false
    private var tabCloseTitle: String { closesWindowsOnRelease ? L("ウィンドウを閉じる") : L("元の位置に戻してタブから解除") }
    var onReleaseTabs: ((TabReleaseRequest) -> Void)?
    var onToolbarMenuTracking: ((Bool) -> Void)?
    var onAutoHiddenToolbarMouseDown: ((NSEvent) -> Void)?
    var onTabDragBegin: ((Int, String, NSButton) -> Void)?
    var onTabDragMove: ((String, NSPasteboard, NSButton, NSPoint) -> Void)?
    var onTabDragEnd: ((String, NSPasteboard, NSPoint, Bool) -> Void)?
    var acceptsExternalTab: ((String, NSButton?) -> Bool)?
    var onExternalTabDrop: ((String, NSButton?, Int?, Int?) -> Bool)?
    var canCombinePanes: (() -> Bool)?
    var onCombinePanes: (() -> Void)?
    var onUngroupTab: ((Int) -> Void)?
    /// Ungroups the combined tab being shown, from the combine button.
    var onUngroupShownTab: (() -> Void)?
    private(set) var combineButtonUngroups = false
    let addButton = makeButton(symbol: "plus", title: L("新しいタブ"), width: 26)
    let combineButton = makeButton(
        symbol: "rectangle.stack.badge.plus", title: L("表示中のペインを1つのタブにまとめる"), width: 26
    )
    let permissionButton = makeButton(symbol: "gearshape", title: L("権限設定"), width: 26)
    let columnSelector = GridSelectorButton(frame: .zero, pullsDown: false)
    let rowSelector = GridSelectorButton(frame: .zero, pullsDown: false)
    let workspaceButton = NSButton(title: "", target: nil, action: nil)
    /// Opens the workspace menu from the compact tab bar, which hides the workspace name.
    let workspaceMenuButton = makeButton(symbol: "ellipsis.circle", title: L("ワークスペースの操作"), width: 26)
    var workspaceMenu: (() -> NSMenu)?
    private var toolbar: NSStackView!
    private let titlebarControls = WorkspaceWindowButtonGroup()
    private static let titlebarControlsWidth: CGFloat = 64
    private lazy var titlebarControlsWidth = titlebarControls.widthAnchor.constraint(
        equalToConstant: Self.titlebarControlsWidth
    )
    /// Stand-ins for the native window buttons, shown in the revealed bar while the top tab bar is auto-hidden.
    private var autoHiddenWindowButtons: [NSButton] = []
    private let toolbarHost = NSView()
    private let toolbarBackdrop = WorkspaceTabBarBackdrop()
    private let toolbarGripMark = WorkspaceResizeGripMark()
    private let dragSpace = WorkspaceToolbarDragSpace()
    private var dragSpaceWidths: [NSLayoutConstraint] = []
    private let compactHandle = WorkspaceCompactControlsHandle()
    private var compactHandleSize: [NSLayoutConstraint] = []
    private let compactTray = WorkspaceCompactControlsTray()
    private var compactTrayConstraints: [NSLayoutConstraint] = []
    private var clippedTabDividerLeading: NSLayoutConstraint!
    private(set) var compactControlsRevealed = false
    private var compactControlsExitDate: Date?
    private var compactControlsTimer: Timer?
    static let compactControlsHideDelay: TimeInterval = 0.3
    private var metrics: TabBarMetrics { compactTabBar ? .compact : .regular }
    private var toolbarConstraints: [NSLayoutConstraint] = []
    private var toolbarOverlayConstraints: [NSLayoutConstraint] = []
    private var placementConstraints: [NSLayoutConstraint] = []
    private var horizontalTabConstraints: [NSLayoutConstraint] = []
    private var verticalTabConstraints: [NSLayoutConstraint] = []
    private var preferredVerticalTabHeight: NSLayoutConstraint!
    private lazy var horizontalStripHeight = tabs.heightAnchor.constraint(equalToConstant: 32)
    private lazy var horizontalViewportHeight = tabScroll.heightAnchor.constraint(equalToConstant: 32)
    private lazy var horizontalHostHeight = toolbarHost.heightAnchor.constraint(equalToConstant: 34)
    private var toolbarPanel: WorkspaceToolbarPanel?
    private var toolbarPanelContent: WorkspaceToolbarPanelBackground?
    private let autoHideHandle = WorkspaceAutoHideHandle()
    private static let autoHideHandleThickness: CGFloat = 6
    var isAutoHideHandleVisible: Bool { !autoHideHandle.isHiddenOrHasHiddenAncestor && autoHideHandle.window != nil }
    private(set) var autoHideTabBar = false
    private(set) var autoHiddenToolbarVisible = false
    private(set) var tabBarPosition: TabBarPosition = .top
    private static let minimumWorkspaceNameWidth: CGFloat = 48
    private(set) var verticalTabBarWidth: CGFloat = CGFloat(VerticalTabBarWidthSettings.defaultWidth)
    private var verticalTabScrollWidth: NSLayoutConstraint!
    private var hasManagedWindows = false
    private var settingGrid = false
    private weak var dragSource: NSButton?
    private var dragGroup: WorkspaceTabGroup?
    private var dragPlaceholder: NSView?
    private var dragToken: String?
    /// The dragged tab is a combined tab: it can only change its place in the tab bar.
    private var dragReordersOnly = false
    private var dragInitialOrder: [Int]?
    private var dragAnchorX: CGFloat = 0
    private var dragAnchorY: CGFloat = 0
    private var dragAnchorInGroup = NSPoint.zero
    private var dragPreviewImage: NSImage?
    private var isPaneTabDrag = false
    private var paneDropOverlay: WorkspaceTabDropOverlay?
    private(set) var windowDropPanel: NSPanel?
    private weak var windowDropLabel: NSTextField?
    private weak var windowDropPreviewImage: NSImageView?
    private(set) var windowDropPreview: NSView?
    private var windowDropPreviewWidth: NSLayoutConstraint?
    private(set) var tabDragPreviewPanel: NSPanel?
    private weak var tabDragPreviewImageView: NSImageView?

    private let tabScroll = NSScrollView()
    private var tabPreviewPanel: NSPanel?
    private weak var tabPreviewImageView: NSImageView?
    var isTabPreviewVisible: Bool { tabPreviewPanel?.isVisible == true }
    var tabPreviewFrame: NSRect? { tabPreviewPanel?.frame }
    private let clippedTabDivider = NSBox()
    let noticeMark = WorkspaceNoticeMark()
    var currentNoticeText: String? { noticeMark.message }
    private let empty = WorkspaceEmptyLabel(
        wrappingLabelWithString: L("別のウィンドウをここへ移動して離す\nまたは、上の ＋ から追加\n\n異なるアプリをタブで切り替えられます。")
    )
    private var maximumTabWidth: NSLayoutConstraint!
    private var preferredTabWidth: NSLayoutConstraint!
    struct Tab {
        let id: UUID
        let view: WorkspaceTabGroup
        let select: WorkspaceTabButton
        let close: NSButton
        fileprivate let pin: NSImageView
        fileprivate let constraint: NSLayoutConstraint
        fileprivate let titleHeight: NSLayoutConstraint
        fileprivate let groupHeight: NSLayoutConstraint
    }

    private var tabSizing: [Tab] = []
    private var tabItems: [UUID: WorkspaceTabItem] = [:]
    private var groupedApplicationTabs: [WorkspaceTabIconGroup: [WorkspaceTabItem]] = [:]
    private var appTabChooser: ApplicationTabChooser?
    var tabPointerLocation: () -> NSPoint = { NSEvent.mouseLocation }
    var isAppTabChooserShown: Bool { appTabChooser?.isShown == true }
    var hoveredAppChoiceID: UUID? { appTabChooser?.hoveredID }

    func dismissAppTabChooser() {
        appTabChooser?.close()
        appTabChooser = nil
    }

    private var updatingTabWidths = false
    private var pointerInToolbar = false
    private var toolbarTracking: NSTrackingArea?
    private var closeSizing: (constraints: [NSLayoutConstraint], windowSize: NSSize)?
    private var tabWheelGesture = TabWheelGesture()
    private var tabReorderGesture = TabWheelGesture()
    private(set) var switchesTabsOnScroll = true

    override init(frame: NSRect) {
        super.init(frame: frame)
        build()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        build()
    }

    deinit {
        windowDropPanel?.close()
        tabDragPreviewPanel?.close()
        tabPreviewPanel?.close()
        toolbarPanel?.close()
    }

    func showTabPreview(_ image: CGImage) {
        if tabPreviewPanel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .floating
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = true
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.isExcludedFromWindowsMenu = true
            panel.collectionBehavior = [.transient, .ignoresCycle]
            let imageView = NSImageView()
            imageView.imageScaling = .scaleNone
            imageView.wantsLayer = true
            imageView.layer?.backgroundColor = NSColor.clear.cgColor
            imageView.translatesAutoresizingMaskIntoConstraints = false
            panel.contentView?.addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.leadingAnchor.constraint(equalTo: panel.contentView!.leadingAnchor),
                imageView.trailingAnchor.constraint(equalTo: panel.contentView!.trailingAnchor),
                imageView.topAnchor.constraint(equalTo: panel.contentView!.topAnchor),
                imageView.bottomAnchor.constraint(equalTo: panel.contentView!.bottomAnchor),
            ])
            tabPreviewPanel = panel
            tabPreviewImageView = imageView
        }
        tabPreviewImageView?.image = NSImage(
            cgImage: image, size: NSSize(width: image.width, height: image.height)
        )
        let panel = tabPreviewPanel!
        panel.setContentSize(NSSize(width: image.width, height: image.height))
        let size = panel.frame.size
        let point = tabPointerLocation()
        let visible = NSScreen.screens.first(where: { $0.frame.contains(point) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame ?? .zero
        let chooser = hoveredAppChoiceID == nil ? nil : appTabChooser?.screenFrame
        var origin = NSPoint(x: point.x + 16, y: chooser.map { $0.maxY + 4 } ?? (point.y + 16))
        if origin.x + size.width > visible.maxX { origin.x = point.x - size.width - 16 }
        if origin.y + size.height > visible.maxY {
            origin.y = (chooser.map { $0.minY - 4 } ?? (point.y - 16)) - size.height
        }
        origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
        origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
    }

    func hideTabPreview() {
        tabPreviewPanel?.orderOut(nil)
    }

    func isPointerOverTab(_ id: UUID, at screenPoint: NSPoint? = nil) -> Bool {
        let screenPoint = screenPoint ?? tabPointerLocation()
        if appTabMembers(for: id) != nil { return appTabChooser?.choiceID(at: screenPoint) == id }
        guard let tab = tabSizing.first(where: { $0.id == id }),
              !tab.view.isFloating,
              let window = tab.view.window, window.isVisible
        else { return false }
        let point = tab.view.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        return tab.view.visibleRect.contains(point)
    }

    override func layout() {
        super.layout()
        if let closeSizing, closeSizing.windowSize != bounds.size { endCloseSizing() }
        updateTabWidths()
        updateClippedTabDivider()
        updateToolbarPanelFrame()
        updateToolbarGripMark()
        autoHideHandle.frame = autoHideHandleRect
    }

    override func mouseEntered(with event: NSEvent) {
        if event.trackingArea === toolbarTracking { pointerInToolbar = true } else { super.mouseEntered(with: event) }
    }

    override func mouseExited(with event: NSEvent) {
        if event.trackingArea === toolbarTracking {
            pointerInToolbar = false
            endCloseSizing()
        } else {
            super.mouseExited(with: event)
        }
    }

    private func endCloseSizing() {
        guard let closeSizing else { return }
        NSLayoutConstraint.deactivate(closeSizing.constraints)
        self.closeSizing = nil
        updateTabWidths()
        needsLayout = true
    }

    private func handleTabScrollWheel(_ event: NSEvent, over id: UUID) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if flags == [.shift] {
            let delta = event.deltaY == 0 ? event.deltaX : event.deltaY
            let handled = tabReorderGesture.handle(
                deltaY: delta,
                phase: event.phase,
                momentumPhase: event.momentumPhase
            )
            if let direction = handled.direction { _ = reorderTab(id, by: direction) }
            return handled.consumed
        }
        guard switchesTabsOnScroll, flags.isEmpty,
              onTabScroll != nil, !tabBarPosition.isVertical, !tabScroll.isHidden,
              tabScroll.contentView.bounds.width >= tabs.bounds.width - 1
        else { return false }
        let handled = tabWheelGesture.handle(
            deltaY: event.deltaY,
            phase: event.phase,
            momentumPhase: event.momentumPhase
        )
        if let direction = handled.direction { onTabScroll?(direction) }
        return handled.consumed
    }

    func setSwitchesTabsOnScroll(_ enabled: Bool) {
        guard switchesTabsOnScroll != enabled else { return }
        switchesTabsOnScroll = enabled
        tabWheelGesture = TabWheelGesture()
    }

    @discardableResult
    func reorderTab(_ id: UUID, by direction: Int) -> Bool {
        guard abs(direction) == 1, let index = tabSizing.firstIndex(where: { $0.id == id }),
              let onReorderTabs
        else { return false }
        let destination = index + direction
        guard tabSizing.indices.contains(destination) else { return false }
        var order = Array(tabSizing.indices)
        order.swapAt(index, destination)
        onReorderTabs(order)
        return true
    }

    @objc private func updateClippedTabDivider() {
        let visible = tabScroll.documentVisibleRect
        clippedTabDivider.isHidden = tabBarPosition.isVertical || tabScroll.isHidden || visible.isEmpty
            || visible.minX <= tabs.bounds.minX + 0.5
    }

    var toolbarPanelWindowNumber: Int? { toolbarPanel?.windowNumber }
    var autoHiddenToolbarPanel: NSPanel? { toolbarPanel }
    private var toolbarScreenFrame: NSRect? {
        if autoHideTabBar, let toolbarPanel { return toolbarPanel.frame }
        guard let toolbarWindow = toolbar.window else { return nil }
        return toolbarWindow.convertToScreen(toolbar.convert(toolbar.bounds, to: nil))
    }

    /// Where the tab bar sits, whether it is embedded or auto-hidden.
    private var toolbarHostScreenFrame: NSRect {
        guard let window else { return .zero }
        return window.convertToScreen(toolbarHost.convert(toolbarHost.bounds, to: nil))
    }

    /// The edge strip kept visible while the tab bar is auto-hidden; hovering it reveals the bar.
    private var autoHideHandleRect: NSRect {
        let thickness = Self.autoHideHandleThickness
        switch tabBarPosition {
        case .top:
            return NSRect(x: bounds.minX, y: bounds.maxY - thickness, width: bounds.width, height: thickness)
        case .bottom:
            return NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: thickness)
        case .left:
            return NSRect(x: bounds.minX, y: bounds.minY + 3, width: thickness, height: max(0, bounds.height - 37))
        case .right:
            return NSRect(x: bounds.maxX - thickness, y: bounds.minY + 3, width: thickness,
                          height: max(0, bounds.height - 37))
        }
    }

    var toolbarHoverFrame: NSRect {
        guard let window else { return .zero }
        return window.convertToScreen(convert(autoHideHandleRect, to: nil))
    }

    func setTabBarPosition(_ position: TabBarPosition) {
        guard tabBarPosition != position else { return }
        endCloseSizing()
        endTabDrag()
        hideWindowDropTarget()
        tabBarPosition = position
        titlebarControls.isHidden = position != .top
        NSLayoutConstraint.deactivate(position.isVertical ? horizontalTabConstraints : verticalTabConstraints)
        tabs.orientation = position.isVertical ? .vertical : .horizontal
        toolbar.orientation = position.isVertical ? .vertical : .horizontal
        toolbar.alignment = position.isVertical ? .centerX : .centerY
        tabScroll.hasHorizontalScroller = !position.isVertical
        tabScroll.hasVerticalScroller = position.isVertical
        NSLayoutConstraint.activate(position.isVertical ? verticalTabConstraints : horizontalTabConstraints)
        if autoHideTabBar { configureToolbarOverlay() }
        updateWindowButtons()
        autoHideHandle.isVertical = position.isVertical
        configureCompactControls()
        configurePlacement()
        if showsTabIconsOnly || groupsTabsByApp { reconfigureTabs() }
        updateTabWidths()
        needsLayout = true
        layoutSubtreeIfNeeded()
        updateToolbarPanelFrame()
    }

    func setVerticalTabBarWidth(_ width: CGFloat) {
        guard verticalTabBarWidth != width else { return }
        verticalTabBarWidth = width
        verticalTabScrollWidth.constant = width - 10
        if tabBarPosition.isVertical { configurePlacement() }
        updateTabWidths()
        layoutSubtreeIfNeeded()
    }

    func setWorkspaceName(_ name: String) {
        workspaceButton.title = name
        workspaceButton.toolTip = name
    }

    /// The controls that the compact tab bar keeps out of sight until its handle is hovered.
    private var compactTrayControls: [NSView] { [combineButton, columnSelector, rowSelector, permissionButton] }

    private func applyCompactTabBar() {
        endTabDrag()
        endCloseSizing()
        hideWindowDropTarget()
        let metrics = metrics
        toolbar.spacing = metrics.toolbarSpacing
        toolbar.edgeInsets = NSEdgeInsets(top: 0, left: metrics.toolbarInset, bottom: 0, right: metrics.toolbarInset)
        clippedTabDividerLeading.constant = 1 - metrics.toolbarSpacing
        workspaceButton.isHidden = compactTabBar
        // The handle is the grip of the compact tab bar; the drag space only takes what the tabs leave.
        for constraint in dragSpaceWidths {
            constraint.constant = compactTabBar ? 0 : 30
        }
        if compactTabBar {
            compactTray.stack.addArrangedSubview(workspaceMenuButton)
            for view in compactTrayControls {
                toolbar.removeArrangedSubview(view)
                view.removeFromSuperview()
                compactTray.stack.addArrangedSubview(view)
            }
            toolbar.addArrangedSubview(compactHandle)
            toolbar.setVisibilityPriority(.mustHold, for: compactHandle)
            toolbar.addSubview(compactTray, positioned: .above, relativeTo: nil)
            configureCompactControls()
        } else {
            setCompactControlsRevealed(false)
            NSLayoutConstraint.deactivate(compactHandleSize + compactTrayConstraints)
            compactTray.removeFromSuperview()
            toolbar.removeArrangedSubview(compactHandle)
            compactHandle.removeFromSuperview()
            compactTray.stack.removeArrangedSubview(workspaceMenuButton)
            workspaceMenuButton.removeFromSuperview()
            for view in compactTrayControls {
                compactTray.stack.removeArrangedSubview(view)
                view.removeFromSuperview()
                toolbar.addArrangedSubview(view)
                toolbar.setVisibilityPriority(.mustHold, for: view)
            }
        }
        for tab in tabSizing {
            applyMetrics(to: tab)
        }
        updateStripHeight()
        updateTabWidths()
        needsLayout = true
        layoutSubtreeIfNeeded()
        updateToolbarPanelFrame()
    }

    private func applyTabBarOpacity() {
        toolbarBackdrop.opacity = tabBarOpacity
        toolbarPanelContent?.opacity = tabBarOpacity
        updateToolbarGripMark()
        needsDisplay = true
    }

    override var translucentBackgroundRect: NSRect? {
        tabBarOpacity < 1 && !toolbarHost.isHidden ? toolbarHost.frame : nil
    }

    /// Along the bottom or right edge, the bar's backdrop covers the resize grip.
    private func updateToolbarGripMark() {
        let grip = toolbarHost.convert(WorkspaceResize.grip(in: bounds), from: self).intersection(toolbarHost.bounds)
        toolbarGripMark.isHidden = tabBarOpacity >= 1 || grip.isEmpty
        guard !grip.isEmpty, toolbarGripMark.frame != grip else { return }
        toolbarGripMark.frame = grip
        toolbarGripMark.needsDisplay = true
    }

    private func configureCompactControls() {
        guard compactTabBar else { return }
        let vertical = tabBarPosition.isVertical
        NSLayoutConstraint.deactivate(compactHandleSize + compactTrayConstraints)
        compactHandle.isVertical = vertical
        compactHandleSize = [
            compactHandle.widthAnchor.constraint(equalToConstant: vertical ? 40 : 12),
            compactHandle.heightAnchor.constraint(equalToConstant: vertical ? 12 : 22),
        ]
        compactTray.stack.orientation = vertical ? .vertical : .horizontal
        compactTray.stack.alignment = vertical ? .centerX : .centerY
        compactTrayConstraints = vertical
            ? [
                compactTray.bottomAnchor.constraint(equalTo: compactHandle.topAnchor, constant: -2),
                compactTray.centerXAnchor.constraint(equalTo: toolbar.centerXAnchor),
            ]
            : [
                compactTray.trailingAnchor.constraint(equalTo: compactHandle.leadingAnchor, constant: -2),
                compactTray.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            ]
        NSLayoutConstraint.activate(compactHandleSize + compactTrayConstraints)
    }

    var compactControlsHandleScreenFrame: NSRect? { screenFrame(of: compactHandle) }
    var compactControlsScreenFrame: NSRect? { screenFrame(of: compactTray) }

    private func screenFrame(of view: NSView) -> NSRect? {
        guard let window = view.window, !view.isHiddenOrHasHiddenAncestor else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }

    /// Shows the compact tab bar's controls while the pointer is on its handle or on them, and hides them shortly
    /// after it leaves.
    func updateCompactControlsHover(at point: NSPoint, now: Date = Date()) {
        guard compactTabBar, let handle = compactControlsHandleScreenFrame else {
            setCompactControlsRevealed(false)
            return
        }
        let overControls = compactControlsRevealed
            && compactControlsScreenFrame.map { $0.insetBy(dx: -4, dy: -4).contains(point) } == true
        if handle.insetBy(dx: -1, dy: -1).contains(point) || overControls {
            setCompactControlsRevealed(true)
        } else if compactControlsRevealed {
            let exit = compactControlsExitDate ?? now
            compactControlsExitDate = exit
            if now.timeIntervalSince(exit) >= Self.compactControlsHideDelay { setCompactControlsRevealed(false) }
        }
    }

    private func setCompactControlsRevealed(_ revealed: Bool) {
        let revealed = revealed && compactTabBar
        compactControlsExitDate = nil
        guard compactControlsRevealed != revealed else { return }
        compactControlsRevealed = revealed
        compactTray.isHidden = !revealed
        compactControlsTimer?.invalidate()
        compactControlsTimer = nil
        guard revealed else { return }
        // A default-mode timer pauses while a control's menu is open, so the controls stay until it closes.
        compactControlsTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                self.updateCompactControlsHover(at: NSEvent.mouseLocation)
            }
        }
    }

    func setAutoHideTabBar(_ enabled: Bool) {
        guard enabled != autoHideTabBar else { return }
        endCloseSizing()
        pointerInToolbar = false
        if enabled {
            autoHideTabBar = true
            createToolbarPanelIfNeeded()
            NSLayoutConstraint.deactivate(toolbarConstraints)
            toolbar.removeFromSuperview()
            toolbarPanelContent?.addSubview(toolbar)
            configureToolbarOverlay()
            toolbarHost.isHidden = true
            autoHideHandle.isHidden = false
            configurePlacement()
            updateWindowButtons()
            layoutSubtreeIfNeeded()
            updateToolbarPanelFrame()
        } else {
            hideAutoHiddenToolbar()
            NSLayoutConstraint.deactivate(toolbarOverlayConstraints)
            toolbar.removeFromSuperview()
            toolbarHost.addSubview(toolbar)
            NSLayoutConstraint.activate(toolbarConstraints)
            toolbarHost.isHidden = false
            autoHideHandle.isHidden = true
            autoHideTabBar = false
            if showsTabPanda { tabs.needsLayout = true }
            configurePlacement()
            updateWindowButtons()
            layoutSubtreeIfNeeded()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateWindowButtons()
    }

    /// While the top tab bar is auto-hidden the panes reach the top edge, so the native window buttons would sit over
    /// a pane window and pass their clicks through to it; the revealed bar shows working copies instead.
    private func updateWindowButtons() {
        let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let replaces = autoHideTabBar && tabBarPosition == .top
        autoHiddenWindowButtons.forEach { $0.removeFromSuperview() }
        autoHiddenWindowButtons = []
        guard let window else { return }
        for type in types {
            window.standardWindowButton(type)?.isHidden = replaces
        }
        guard replaces else {
            titlebarControlsWidth.constant = Self.titlebarControlsWidth
            return
        }
        let actions: [NSWindow.ButtonType: Selector] = [
            .closeButton: #selector(NSWindow.performClose(_:)),
            .miniaturizeButton: #selector(NSWindow.performMiniaturize(_:)),
            .zoomButton: #selector(NSWindow.performZoom(_:)),
        ]
        var width = Self.titlebarControlsWidth
        let styles: [NSWindow.ButtonType: NSWindow.StyleMask] = [
            .closeButton: .closable, .miniaturizeButton: .miniaturizable, .zoomButton: .resizable,
        ]
        for (index, type) in types.enumerated() {
            let native = window.standardWindowButton(type)?.frame
            let button = WorkspaceWindowButton(type, size: native?.size ?? NSSize(width: 14, height: 14))
            button.target = window
            button.action = actions[type]
            button.isEnabled = styles[type].map(window.styleMask.contains) ?? false
            button.translatesAutoresizingMaskIntoConstraints = false
            titlebarControls.addSubview(button)
            let leading = native?.minX ?? CGFloat(7 + 20 * index)
            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: titlebarControls.leadingAnchor, constant: leading),
                button.centerYAnchor.constraint(equalTo: titlebarControls.centerYAnchor),
                button.widthAnchor.constraint(equalToConstant: button.frame.width),
                button.heightAnchor.constraint(equalToConstant: button.frame.height),
            ])
            width = max(width, leading + button.frame.width + 4)
            autoHiddenWindowButtons.append(button)
        }
        // Newer macOS spaces the buttons wider than the embedded bar's slot.
        titlebarControlsWidth.constant = width
    }

    private func configureToolbarOverlay() {
        guard let content = toolbarPanelContent else { return }
        NSLayoutConstraint.deactivate(toolbarOverlayConstraints)
        toolbarOverlayConstraints = [
            toolbar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            toolbar.topAnchor.constraint(equalTo: content.topAnchor),
            toolbar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ]
        NSLayoutConstraint.activate(toolbarOverlayConstraints)
    }

    func setAutoHiddenToolbarVisible(_ visible: Bool, animatePanda: Bool = true) {
        if visible || !animatePanda { tabs.panda?.cancelJump() }
        guard autoHideTabBar, autoHiddenToolbarVisible != visible else { return }
        autoHiddenToolbarVisible = visible
        updateToolbarPanelFrame()
        if visible {
            toolbarPanel?.orderFrontRegardless()
            if showsTabPanda { tabs.needsLayout = true }
        } else {
            if animatePanda { tabs.panda?.jump(from: tabs) }
            tabs.panda?.hide()
            endCloseSizing()
            pointerInToolbar = false
            appTabChooser?.close()
            setCompactControlsRevealed(false)
            titlebarControls.resetPointer()
            toolbarPanel?.orderOut(nil)
        }
    }

    func hideAutoHiddenToolbar() {
        setAutoHiddenToolbarVisible(false, animatePanda: false)
    }

    private func createToolbarPanelIfNeeded() {
        guard toolbarPanel == nil else { return }
        let panel = WorkspaceToolbarPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.allowsToolTipsWhenApplicationIsInactive = true
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.collectionBehavior = [.transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.onMouseDown = { [weak self] event in self?.onAutoHiddenToolbarMouseDown?(event) }

        let content = WorkspaceToolbarPanelBackground()
        content.chrome = self
        content.opacity = tabBarOpacity
        panel.contentView = content
        toolbarPanel = panel
        toolbarPanelContent = content
    }

    func updateToolbarPanelFrame() {
        guard autoHideTabBar, let toolbarPanel, window != nil else { return }
        toolbarPanel.setFrame(toolbarHostScreenFrame, display: false)
    }

    private func updateTabWidths() {
        guard !updatingTabWidths, dragSource == nil, closeSizing == nil, toolbar != nil else { return }
        updatingTabWidths = true
        defer { updatingTabWidths = false }

        let visibleTabs = tabSizing.filter { !$0.view.isHidden }
        let fixedGroupWidth = metrics.chromeWidth(showsClose: true)
        if tabBarPosition.isVertical {
            setSecondRow(nil)
            let verticalContentWidth = verticalTabBarWidth - 10 - fixedGroupWidth
            let selected = showsTabPanda ? visibleTabs.first { tabItems[$0.id]?.selected == true } : nil
            for tab in tabSizing {
                tab.constraint.constant = verticalContentWidth
                    + metrics.chromeWidth(showsClose: tabItems[tab.id]?.tabPinned != true)
                // The bar keeps its width, so a panda without room beside the icon and marks naps below them.
                setPandaBelow(tab.id == selected?.id
                    && tab.select.pandaFittingWidth(centeredIcon: false) > verticalContentWidth, for: tab)
            }
            if let windowDropPreviewWidth, windowDropPreviewWidth.constant != verticalContentWidth + fixedGroupWidth {
                windowDropPreviewWidth.constant = verticalContentWidth + fixedGroupWidth
            }
            let count = visibleTabs.count + (windowDropPreviewWidth == nil ? 0 : 1)
            let naturalHeight = CGFloat(count) * metrics.tabHeight + CGFloat(max(0, count - 1)) * tabs.spacing
                + (selected?.view.pandaRowHeight ?? 0)
            let controls = toolbar.arrangedSubviews.filter { $0 !== tabScroll && !$0.isHidden }
            let fixedHeight = controls.reduce(CGFloat(0)) { $0 + $1.fittingSize.height }
                + CGFloat(controls.count) * toolbar.spacing + toolbar.edgeInsets.top + toolbar.edgeInsets.bottom
            preferredVerticalTabHeight.constant = min(naturalHeight, max(0, bounds.height - 37 - fixedHeight))
            return
        }
        let nameWidth = workspaceButton.isHidden ? 0
            : min(ceil(workspaceButton.intrinsicContentSize.width), Self.minimumWorkspaceNameWidth)
        // Hidden views are detached from the bar and take no space.
        let controls = toolbar.arrangedSubviews.filter { $0 !== tabScroll && !$0.isHidden }
        let fixedControlsWidth = controls
            .filter { $0 !== workspaceButton }
            .reduce(nameWidth) { $0 + $1.fittingSize.width }
        let toolbarGaps = CGFloat(controls.count) * toolbar.spacing
        let availableWidth = max(
            0,
            bounds.width - fixedControlsWidth - toolbarGaps
                - toolbar.edgeInsets.left - toolbar.edgeInsets.right
        )
        let pinnedCount = visibleTabs.filter { tabItems[$0.id]?.tabPinned == true }.count
        let regularCount = visibleTabs.count - pinnedCount + (windowDropPreviewWidth == nil ? 0 : 1)
        let pinnedTotalWidth = CGFloat(pinnedCount)
            * (WindowGeometry.iconOnlyTabContentWidth + metrics.chromeWidth(showsClose: false))
            + CGFloat(max(0, pinnedCount - 1)) * tabs.spacing
        let dividerSpacing = pinnedCount > 0 && regularCount > 0 ? tabs.spacing : 0
        let regularAvailableWidth = max(0, availableWidth - pinnedTotalWidth - dividerSpacing)
        let maximumContent = showsTabIconsOnly ? WindowGeometry.iconOnlyTabContentWidth
            : WindowGeometry.maximumTabContentWidth
        // A second row would make the bar taller and resize the panes, so the warning mark only squeezes the tabs.
        let markWidth = noticeMark.isHidden ? 0 : WorkspaceNoticeMark.size + toolbar.spacing
        let layout = WindowGeometry.horizontalTabRows(
            count: regularCount, available: regularAvailableWidth, chrome: fixedGroupWidth, spacing: tabs.spacing,
            wrap: wrapsCrowdedTabs, maximumContent: groupsTabsByApp ? .greatestFiniteMagnitude : maximumContent,
            transient: markWidth
        )
        setSecondRow(layout.secondRow.map { $0 + pinnedCount })
        for tab in tabSizing { setPandaBelow(false, for: tab) }
        let selected = showsTabPanda ? visibleTabs.first { tabItems[$0.id]?.selected == true } : nil
        // The selected tab widens so that the panda fits beside its icon and marks.
        let extra = selected.map { tab in
            let content = tabItems[tab.id]?.tabPinned == true ? WindowGeometry.iconOnlyTabContentWidth
                : layout.contentWidth
            return max(0, tab.select.pandaFittingWidth(centeredIcon: tab.select.imagePosition == .imageOnly) - content)
        } ?? 0
        let targetWidth = min(availableWidth, pinnedTotalWidth + dividerSpacing + layout.viewport + extra)
        if abs(maximumTabWidth.constant - targetWidth) > 0.5 {
            maximumTabWidth.constant = targetWidth
            preferredTabWidth.constant = targetWidth
        }
        for tab in tabSizing {
            let pinned = tabItems[tab.id]?.tabPinned == true
            let contentWidth = pinned
                ? WindowGeometry.iconOnlyTabContentWidth : layout.contentWidth
            let groupWidth = contentWidth + metrics
                .chromeWidth(showsClose: !pinned) + (tab.id == selected?.id ? extra : 0)
            if abs(tab.constraint.constant - groupWidth) > 0.01 {
                tab.constraint.constant = groupWidth
            }
        }
        if let windowDropPreviewWidth,
           abs(windowDropPreviewWidth.constant - layout.contentWidth - fixedGroupWidth) > 0.01 {
            windowDropPreviewWidth.constant = layout.contentWidth + fixedGroupWidth
        }
    }

    private func setPandaBelow(_ below: Bool, for tab: Tab) {
        let row = below ? TabPanda.size.height + WorkspaceTabButtonCell.pandaBelowGap : 0
        tab.view.pandaRowHeight = row
        if tab.groupHeight.constant != metrics.tabHeight + row { tab.groupHeight.constant = metrics.tabHeight + row }
        guard let cell = tab.select.cell as? WorkspaceTabButtonCell, cell.pandaBelow != below else { return }
        cell.pandaBelow = below
        if let item = tabItems[tab.id] { configure(tab, for: item) }
        tab.select.needsDisplay = true
        tabs.needsLayout = true
    }

    /// While closed tabs keep their slots, pull the + button in behind the last visible tab.
    private func fitCloseSizingViewport() {
        guard closeSizing != nil, !tabBarPosition.isVertical, !tabSizing.isEmpty else { return }
        let visibleTabs = tabSizing.filter { !$0.view.isHidden }
        let split = min(tabs.secondRow ?? visibleTabs.count, visibleTabs.count)
        func extent(_ row: ArraySlice<Tab>) -> CGFloat {
            row.reduce(0) { $0 + $1.constraint.constant }
                + CGFloat(max(0, row.count - 1)) * tabs.spacing
        }
        let content = max(extent(visibleTabs[..<split]), extent(visibleTabs[split...]))
        let visible = min(maximumTabWidth.constant, max(0, content - tabScroll.contentView.bounds.minX))
        guard abs(maximumTabWidth.constant - visible) > 0.5 else { return }
        maximumTabWidth.constant = visible
        preferredTabWidth.constant = visible
    }

    private func setSecondRow(_ split: Int?) {
        guard tabs.secondRow != split else { return }
        tabs.secondRow = split
        updateStripHeight()
    }

    private func updateStripHeight() {
        let height = tabs.secondRow == nil ? metrics.tabHeight : 2 * metrics.tabHeight + tabs.spacing
        horizontalStripHeight.constant = height
        horizontalViewportHeight.constant = height
        horizontalHostHeight.constant = height + 2
    }

    private static func makeButton(_ button: NSButton = NSButton(), symbol: String, title: String,
                                   width: CGFloat) -> NSButton {
        button.title = title
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
            button.image = image
            button.imagePosition = .imageOnly
        }
        button.isBordered = false
        button.controlSize = .small
        button.imageScaling = .scaleProportionallyDown
        button.toolTip = title
        button.setAccessibilityLabel(title)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: width),
            button.heightAnchor.constraint(equalToConstant: 22),
        ])
        return button
    }

    static func makeTabCloseButton() -> NSButton {
        makeButton(WorkspaceTabCloseButton(frame: .zero), symbol: "xmark", title: "×", width: TabBarMetrics.closeWidth)
    }

    static func makeTabPinImage() -> NSImageView {
        let pin = NSImageView()
        pin.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: L("固定中"))
        pin.contentTintColor = .controlAccentColor
        pin.imageScaling = .scaleProportionallyDown
        pin.translatesAutoresizingMaskIntoConstraints = false
        pin.toolTip = L("固定中")
        pin.setAccessibilityLabel(L("固定中"))
        NSLayoutConstraint.activate([
            pin.widthAnchor.constraint(equalToConstant: 12),
            pin.heightAnchor.constraint(equalToConstant: 12),
        ])
        return pin
    }

    @objc private func showWorkspaceMenu(_ sender: NSButton) {
        workspaceMenu?().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }

    private func build() {
        registerForDraggedTypes([workspaceTabDragType])
        // Space for the native traffic-light buttons.
        titlebarControlsWidth.isActive = true
        tabs.orientation = .horizontal
        tabScroll.documentView = tabs
        tabScroll.hasHorizontalScroller = true
        tabScroll.scrollerStyle = .overlay
        tabScroll.autohidesScrollers = true
        tabScroll.drawsBackground = false
        tabScroll.automaticallyAdjustsContentInsets = false
        tabScroll.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        tabScroll.isHidden = true
        tabs.translatesAutoresizingMaskIntoConstraints = false
        maximumTabWidth = tabScroll.widthAnchor.constraint(lessThanOrEqualToConstant: 0)
        preferredTabWidth = tabScroll.widthAnchor.constraint(equalToConstant: 0)
        preferredTabWidth.priority = NSLayoutConstraint.Priority(749)
        horizontalTabConstraints = [
            tabs.leadingAnchor.constraint(equalTo: tabScroll.contentView.leadingAnchor),
            tabs.topAnchor.constraint(equalTo: tabScroll.contentView.topAnchor),
            horizontalStripHeight,
            horizontalViewportHeight,
            tabScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 0),
            maximumTabWidth,
            preferredTabWidth,
        ]
        preferredVerticalTabHeight = tabScroll.heightAnchor.constraint(equalToConstant: 0)
        preferredVerticalTabHeight.priority = NSLayoutConstraint.Priority(749)
        verticalTabScrollWidth = tabScroll.widthAnchor.constraint(equalToConstant: verticalTabBarWidth)
        verticalTabConstraints = [
            tabs.leadingAnchor.constraint(equalTo: tabScroll.contentView.leadingAnchor),
            tabs.topAnchor.constraint(equalTo: tabScroll.contentView.topAnchor),
            tabs.widthAnchor.constraint(equalTo: tabScroll.contentView.widthAnchor),
            verticalTabScrollWidth,
            tabScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 0),
            preferredVerticalTabHeight,
        ]
        NSLayoutConstraint.activate(horizontalTabConstraints)
        dragSpace.chrome = self
        dragSpace.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let preferredDragWidth = dragSpace.widthAnchor.constraint(equalToConstant: 30)
        preferredDragWidth.priority = .defaultLow
        dragSpaceWidths = [dragSpace.widthAnchor.constraint(greaterThanOrEqualToConstant: 30), preferredDragWidth]
        NSLayoutConstraint.activate(dragSpaceWidths)
        dragSpace.toolTip = L("ドラッグして移動 / ダブルクリックで最大化")
        compactHandle.chrome = self
        compactHandle.toolTip = L("ドラッグして移動 / ダブルクリックで最大化")
        compactTray.chrome = self
        compactTray.isHidden = true
        compactTray.translatesAutoresizingMaskIntoConstraints = false
        workspaceMenuButton.target = self
        workspaceMenuButton.action = #selector(showWorkspaceMenu(_:))
        configureSelector(columnSelector, prefix: L("横"), axis: .horizontal)
        configureSelector(rowSelector, prefix: L("縦"), axis: .vertical)
        combineButton.target = self
        combineButton.action = #selector(combineButtonPressed)
        combineButton.isEnabled = false
        workspaceButton.isBordered = false
        workspaceButton.font = .boldSystemFont(ofSize: 12)
        workspaceButton.contentTintColor = .secondaryLabelColor
        workspaceButton.lineBreakMode = .byTruncatingTail
        workspaceButton.alignment = .left
        workspaceButton.toolTip = L("ワークスペースの操作")
        workspaceButton.target = self
        workspaceButton.action = #selector(showWorkspaceMenu(_:))
        for button in [addButton, workspaceButton, workspaceMenuButton, combineButton, columnSelector, rowSelector,
                       permissionButton] {
            _ = WorkspaceControlHover(on: button)
        }
        // Hug the name tightly and let tabs take its space first; keep a short prefix visible.
        workspaceButton.setContentHuggingPriority(NSLayoutConstraint.Priority(490), for: .horizontal)
        workspaceButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        workspaceButton.widthAnchor.constraint(lessThanOrEqualToConstant: 160).isActive = true
        let minimumName = workspaceButton.widthAnchor.constraint(
            greaterThanOrEqualToConstant: Self.minimumWorkspaceNameWidth
        )
        minimumName.priority = NSLayoutConstraint.Priority(480)
        minimumName.isActive = true
        let bar = NSStackView(views: [
            titlebarControls, workspaceButton, tabScroll, addButton, dragSpace, noticeMark, combineButton,
            columnSelector, rowSelector, permissionButton,
        ])
        toolbar = bar
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                      owner: self, userInfo: nil)
        toolbarTracking = tracking
        bar.addTrackingArea(tracking)
        bar.wantsLayer = true
        bar.spacing = 4
        bar.alignment = .centerY
        bar.distribution = .fill
        for view in bar.arrangedSubviews {
            bar.setVisibilityPriority(.mustHold, for: view)
        }
        // Holding a view reattaches and shows it.
        noticeMark.isHidden = true
        clippedTabDivider.boxType = .separator
        clippedTabDivider.isHidden = true
        clippedTabDivider.setAccessibilityElement(false)
        clippedTabDivider.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(clippedTabDivider, positioned: .above, relativeTo: nil)
        // Anchored to the tabs rather than the workspace name, which the compact tab bar hides.
        clippedTabDividerLeading = clippedTabDivider.leadingAnchor.constraint(
            equalTo: tabScroll.leadingAnchor, constant: 1 - bar.spacing
        )
        NSLayoutConstraint.activate([
            clippedTabDividerLeading,
            clippedTabDivider.centerYAnchor.constraint(equalTo: tabScroll.centerYAnchor),
            clippedTabDivider.widthAnchor.constraint(equalToConstant: 1),
            clippedTabDivider.heightAnchor.constraint(equalToConstant: 20),
        ])
        tabScroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateClippedTabDivider),
                                               name: NSView.boundsDidChangeNotification, object: tabScroll.contentView)
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
        stage.wantsLayer = true
        stage.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        stage.onActivate = { [weak self] index in self?.onActivateCell?(index) }
        stage.menuForPane = { [weak self] index in self?.paneMenu(for: index) }
        stage.onGeometryChange = { [weak self] in
            guard let self else { return }
            self.needsDisplay = true
            if let overlay = self.paneDropOverlay, let area = overlay.superview {
                overlay.frame = area.bounds
            }
            if !self.settingGrid {
                self.updateGridSelectors()
                self.onPaneLayoutChange?()
            }
        }
        gridContentAreas = stage.areas
        empty.alignment = .center
        empty.font = .systemFont(ofSize: 14)
        empty.textColor = .secondaryLabelColor
        empty.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(empty)
        for view in [toolbarHost, stage] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        autoHideHandle.isHidden = true
        addSubview(autoHideHandle)
        bar.translatesAutoresizingMaskIntoConstraints = false
        toolbarGripMark.chrome = self
        toolbarGripMark.autoresizingMask = [.minXMargin, .maxYMargin]
        toolbarGripMark.isHidden = true
        toolbarHost.addSubview(toolbarBackdrop)
        toolbarHost.addSubview(toolbarGripMark)
        toolbarHost.addSubview(bar)
        toolbarConstraints = [
            bar.leadingAnchor.constraint(equalTo: toolbarHost.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: toolbarHost.trailingAnchor),
            bar.topAnchor.constraint(equalTo: toolbarHost.topAnchor),
            bar.bottomAnchor.constraint(equalTo: toolbarHost.bottomAnchor),
        ]
        NSLayoutConstraint.activate([
            empty.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
            empty.widthAnchor.constraint(lessThanOrEqualTo: stage.widthAnchor, constant: -24),
        ])
        NSLayoutConstraint.activate(toolbarConstraints)
        configurePlacement()
        showNotice(.information(L("⌃ Tab / ⌃ ⇧ Tab でタブを切替")))
    }

    private func configurePlacement() {
        NSLayoutConstraint.deactivate(placementConstraints)
        let host: [NSLayoutConstraint]
        switch tabBarPosition {
        case .top:
            host = [
                toolbarHost.leadingAnchor.constraint(equalTo: leadingAnchor),
                toolbarHost.trailingAnchor.constraint(equalTo: trailingAnchor),
                toolbarHost.topAnchor.constraint(equalTo: topAnchor),
                horizontalHostHeight,
            ]
        case .bottom:
            host = [
                toolbarHost.leadingAnchor.constraint(equalTo: leadingAnchor),
                toolbarHost.trailingAnchor.constraint(equalTo: trailingAnchor),
                toolbarHost.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
                horizontalHostHeight,
            ]
        case .left, .right:
            host = [
                tabBarPosition == .left
                    ? toolbarHost.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3)
                    : toolbarHost.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
                toolbarHost.topAnchor.constraint(equalTo: topAnchor, constant: 34),
                toolbarHost.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
                toolbarHost.widthAnchor.constraint(equalToConstant: verticalTabBarWidth),
            ]
        }
        let handleInset = Self.autoHideHandleThickness + 1
        let stageTop = tabBarPosition == .top && !autoHideTabBar
            ? stage.topAnchor.constraint(equalTo: toolbarHost.bottomAnchor, constant: 1)
            : stage.topAnchor.constraint(equalTo: topAnchor, constant: tabBarPosition == .top ? handleInset : 34)
        placementConstraints = host + [
            stageTop,
            tabBarPosition == .left && !autoHideTabBar
                ? stage.leadingAnchor.constraint(equalTo: toolbarHost.trailingAnchor, constant: 3)
                : stage.leadingAnchor.constraint(
                    equalTo: leadingAnchor, constant: tabBarPosition == .left ? handleInset : 3
                ),
            tabBarPosition == .right && !autoHideTabBar
                ? stage.trailingAnchor.constraint(equalTo: toolbarHost.leadingAnchor, constant: -3)
                : stage.trailingAnchor.constraint(
                    equalTo: trailingAnchor, constant: tabBarPosition == .right ? -handleInset : -3
                ),
            tabBarPosition == .bottom && !autoHideTabBar
                ? stage.bottomAnchor.constraint(equalTo: toolbarHost.topAnchor, constant: -3)
                : stage.bottomAnchor.constraint(
                    equalTo: bottomAnchor, constant: tabBarPosition == .bottom ? -handleInset : -3
                ),
        ]
        NSLayoutConstraint.activate(placementConstraints)
    }

    private func configureSelector(_ selector: GridSelectorButton, prefix: String, axis: PaneLayout.Axis) {
        selector.addItems(withTitles: (1 ... 4).map { "\(prefix)\($0)" })
        selector.addItem(withTitle: L("カスタム"))
        selector.lastItem?.isEnabled = false
        selector.menu?.autoenablesItems = false
        // Keeps the auto-hidden tab bar while the pop-up menu is open.
        selector.menu?.delegate = self
        selector.controlSize = .small
        selector.font = .systemFont(ofSize: 11)
        selector.toolTip = L("%@の分割数", prefix.trimmingCharacters(in: .whitespaces))
            + "\n" + L("右クリックで比率を変更")
        selector.makeRatioMenu = { [weak self] in self?.selectorRatioMenu(along: axis) }
        selector.target = self
        selector.action = #selector(gridSelectorChanged(_:))
        selector.widthAnchor.constraint(equalToConstant: 55).isActive = true
        selector.heightAnchor.constraint(equalToConstant: 22).isActive = true
    }

    private func selectorRatioMenu(along axis: PaneLayout.Axis) -> NSMenu {
        let menu: NSMenu
        if let ratios = stage.ratioMenu(along: axis, containingPaneAt: stage.activeCell) {
            menu = ratios
        } else {
            menu = NSMenu()
            menu.addItem(withTitle: L("この方向には分割されていません"), action: nil, keyEquivalent: "")
        }
        // Keeps the auto-hidden tab bar while the menu is open.
        menu.delegate = self
        return menu
    }

    @objc private func gridSelectorChanged(_ sender: NSPopUpButton) {
        let columns = columnSelector.indexOfSelectedItem
        let rows = rowSelector.indexOfSelectedItem
        let requested = WorkspaceGridSize(
            columns: columns < 4 ? columns + 1 : gridSize.columns,
            rows: rows < 4 ? rows + 1 : gridSize.rows
        )
        updateGridSelectors()
        if requested != gridSize || stage.customLayout != nil { onGridChange?(requested) }
    }

    private func updateGridSelectors() {
        let size = stage.displayedGridSize
        columnSelector.selectItem(at: size.map { $0.columns - 1 } ?? PaneLayout.maximumDivisions)
        rowSelector.selectItem(at: size.map { $0.rows - 1 } ?? PaneLayout.maximumDivisions)
    }

    func setGrid(_ size: WorkspaceGridSize, activeCell: Int, weights: GridWeights? = nil) {
        guard size.isValid else { return }
        let changed = size != gridSize || stage.customLayout != nil
        if changed {
            endTabDrag()
            gridCoveredScreenRects = [:]
            settingGrid = true
            stage.setGrid(size, activeCell: activeCell, weights: weights)
            gridContentAreas = stage.areas
            settingGrid = false
        } else {
            stage.setGrid(size, activeCell: activeCell, weights: weights)
        }
        updateGridSelectors()
        refreshCoverage()
        if changed { onPaneLayoutChange?() }
    }

    func setCustomLayout(_ layout: PaneLayout, activeCell: Int) {
        let changed = stage.customLayout == nil || layout.paneCount != gridAreas.count
        if changed {
            endTabDrag()
            gridCoveredScreenRects = [:]
        }
        settingGrid = true
        stage.setCustomLayout(layout, activeCell: activeCell)
        gridContentAreas = stage.areas
        settingGrid = false
        updateGridSelectors()
        refreshCoverage()
        if changed { onPaneLayoutChange?() }
    }

    func paneMenu(for index: Int) -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        let pin = menu.addItem(
            withTitle: L("ペインを固定"),
            action: gridAreas.count > 1 ? #selector(togglePanePin(_:)) : nil,
            keyEquivalent: ""
        )
        pin.target = self
        pin.tag = index
        pin.state = isPanePinned?(index) == true ? .on : .off
        pin.isEnabled = gridAreas.count > 1
        menu.addItem(.separator())
        func add(_ title: String, _ action: Selector?) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.tag = index
            item.isEnabled = action != nil
        }
        func addSplit(_ title: String, _ axis: PaneLayout.Axis, _ action: Selector) {
            let restriction: PaneSplitRestriction?
            if let splitRestriction {
                restriction = splitRestriction(index, axis)
            } else {
                restriction = stage.paneLayout.canSplitPane(at: index, axis: axis) ? nil : .layout
            }
            if case .minimumSize(let apps) = restriction {
                add(L("%@（%@のウィンドウが収まりません）", title, apps), nil)
            } else {
                add(title, restriction == nil ? action : nil)
            }
        }
        addSplit(L("左右に分割"), .horizontal, #selector(splitPaneHorizontally(_:)))
        addSplit(L("上下に分割"), .vertical, #selector(splitPaneVertically(_:)))
        add(L("ペインを閉じる"), gridAreas.count > 1 ? #selector(closePane(_:)) : nil)
        add(L("この分割を均等にする"), stage.canEqualizePane(at: index) ? #selector(equalizePane(_:)) : nil)
        for (title, axis) in [("左右の比率", PaneLayout.Axis.horizontal), ("上下の比率", .vertical)] {
            add(L(title), nil)
            guard let ratios = stage.ratioMenu(along: axis, containingPaneAt: index) else { continue }
            menu.items.last?.submenu = ratios
            menu.items.last?.isEnabled = true
        }
        menu.addItem(.separator())
        add(L("表示中のペインを1つのタブにまとめる"), canCombinePanes?() == true ? #selector(combinePanes) : nil)
        return menu
    }

    @objc private func combinePanes() { onCombinePanes?() }
    @objc private func combineButtonPressed() { combineButtonUngroups ? onUngroupShownTab?() : onCombinePanes?() }
    @objc private func ungroupTabFromMenu(_ item: NSMenuItem) { onUngroupTab?(item.tag) }

    /// While a combined tab is shown, the combine button ungroups it instead.
    func setCombineButton(ungroups: Bool, enabled: Bool) {
        combineButton.isEnabled = enabled
        guard ungroups != combineButtonUngroups else { return }
        combineButtonUngroups = ungroups
        let title = ungroups ? L("タブのまとめを解除") : L("表示中のペインを1つのタブにまとめる")
        combineButton.image = NSImage(
            systemSymbolName: ungroups ? "rectangle.stack.badge.minus" : "rectangle.stack.badge.plus",
            accessibilityDescription: title
        )
        combineButton.toolTip = title
        combineButton.setAccessibilityLabel(title)
    }

    @objc private func splitPaneHorizontally(_ item: NSMenuItem) { onSplitPane?(item.tag, .horizontal) }
    @objc private func splitPaneVertically(_ item: NSMenuItem) { onSplitPane?(item.tag, .vertical) }
    @objc private func equalizePane(_ item: NSMenuItem) { onEqualizePane?(item.tag) }
    @objc private func closePane(_ item: NSMenuItem) { onClosePane?(item.tag) }
    @objc private func togglePanePin(_ item: NSMenuItem) { onTogglePanePin?(item.tag) }

    func setActiveCell(_ index: Int) { stage.setActiveCell(index) }
    func setPaneIndicators(switchTargetCell: Int?, pinnedCells: Set<Int>) {
        stage.setPaneIndicators(switchTargetCell: switchTargetCell, pinnedCells: pinnedCells)
    }

    @discardableResult
    func fitPanesToMinimumSizes(_ sizes: [Int: CGSize]) -> Bool {
        layoutSubtreeIfNeeded()
        return stage.fitMinimumSizes(sizes)
    }

    func presentFrames(_ frames: [Int: CGRect]) {
        gridCoveredScreenRects = frames.filter { $0.key >= 0 && $0.key < gridAreas.count }
        refreshCoverage()
    }

    func acceptsWindowDrop(at screenPoint: NSPoint) -> Bool {
        guard let window else { return false }
        if autoHideTabBar {
            return (toolbarScreenFrame ?? toolbarHostScreenFrame).contains(screenPoint)
        }
        let point = convert(window.convertFromScreen(NSRect(origin: screenPoint, size: .zero)).origin, from: nil)
        return convert(toolbar.bounds, from: toolbar).contains(point)
            || (!hasManagedWindows && convert(stage.bounds, from: stage).contains(point))
    }

    func showWindowDropTarget(
        at screenPoint: NSPoint, requiresPermission: Bool, application: NSRunningApplication? = nil,
        title: String? = nil
    ) {
        guard acceptsWindowDrop(at: screenPoint), window != nil else { return hideWindowDropTarget() }
        if requiresPermission {
            removeWindowDropPreview()
            showDropFeedback(
                frame: toolbarScreenFrame ?? toolbarHostScreenFrame,
                color: NSColor.systemOrange.withAlphaComponent(0.96),
                message: L("追加にはアクセシビリティの許可が必要です")
            )
            addButton.contentTintColor = .controlAccentColor
            return
        }
        addButton.contentTintColor = nil
        let index = tabInsertionIndex(at: screenPoint)
        if windowDropPreview == nil {
            endCloseSizing()
            let label = title.flatMap { $0.isEmpty ? nil : $0 } ?? application?.localizedName ?? L("ウィンドウを追加")
            let button = WorkspaceTabButton(title: label, target: nil, action: nil)
            button.alignment = .left
            button.isBordered = false
            button.font = .systemFont(ofSize: 12)
            button.lineBreakMode = .byClipping
            if !hidesTabIcons, let icon = application?.icon?.copy() as? NSImage {
                icon.size = NSSize(width: 16, height: 16)
                button.image = icon
                button.imagePosition = underlaysTabIcons ? .noImage : .imageLeading
                button.imageHugsTitle = true
                if let cell = button.cell as? WorkspaceTabButtonCell {
                    cell.underlaysIcons = underlaysTabIcons
                    cell.underlaidIconOpacity = underlaidTabIconOpacity
                }
            }
            let preview = WorkspaceTabGroup(views: [button])
            preview.distribution = .fill
            preview.isFloating = true
            preview.spacing = metrics.titleSpacing
            preview.edgeInsets = NSEdgeInsets(
                top: 0, left: metrics.leadingInset, bottom: 0, right: metrics.trailingInset
            )
            preview.wantsLayer = true
            preview.layer?.cornerRadius = 7
            preview.layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            preview.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
            preview.alphaValue = 0.55
            let width = preview.widthAnchor.constraint(equalToConstant: 100)
            NSLayoutConstraint.activate([
                width,
                button.heightAnchor.constraint(equalToConstant: metrics.titleHeight),
                preview.heightAnchor.constraint(equalToConstant: metrics.tabHeight),
            ])
            windowDropPreview = preview
            windowDropPreviewWidth = width
            tabs.insertArrangedSubview(preview, at: index)
            tabScroll.isHidden = false
            updateTabWidths()
            layoutSubtreeIfNeeded()
        } else if let preview = windowDropPreview, tabs.arrangedSubviews.firstIndex(of: preview) != index {
            tabs.removeArrangedSubview(preview)
            tabs.insertArrangedSubview(preview, at: index)
            tabs.layoutSubtreeIfNeeded()
        }
        showWindowDragToolbarImage()
    }

    func hideWindowDropTarget() {
        windowDropPanel?.orderOut(nil)
        removeWindowDropPreview()
        addButton.contentTintColor = nil
    }

    private func removeWindowDropPreview() {
        guard let preview = windowDropPreview else { return }
        tabs.removeArrangedSubview(preview)
        preview.removeFromSuperview()
        windowDropPreview = nil
        windowDropPreviewWidth = nil
        if tabSizing.isEmpty {
            maximumTabWidth.constant = 0
            preferredTabWidth.constant = 0
            tabScroll.isHidden = true
        } else {
            updateTabWidths()
        }
        needsLayout = true
    }

    private func showWindowDragToolbarImage() {
        guard let toolbarWindow = toolbar.window else { return }
        layoutSubtreeIfNeeded()
        let frame = toolbarWindow.convertToScreen(toolbar.convert(toolbar.bounds, to: nil))
        var visible = toolbarHostScreenFrame
        // The embedded top bar leaves its leading end to the native window buttons.
        if tabBarPosition == .top, !autoHideTabBar {
            visible.origin.x += 64
            visible.size.width = max(0, visible.width - 64)
        }
        let clipped = frame.intersection(visible)
        guard !clipped.isEmpty, !clipped.isNull else {
            windowDropPanel?.orderOut(nil)
            return
        }
        guard let bitmap = toolbar.bitmapImageRepForCachingDisplay(in: toolbar.bounds) else {
            WindowAccess.logger.error("Could not render the window drop toolbar")
            windowDropPanel?.orderOut(nil)
            return
        }
        toolbar.cacheDisplay(in: toolbar.bounds, to: bitmap)
        let image = NSImage(size: toolbar.bounds.size)
        image.addRepresentation(bitmap)
        showDropFeedback(frame: clipped, color: NSColor.windowBackgroundColor.withAlphaComponent(0.96))
        if windowDropPreviewImage == nil {
            let imageView = NSImageView()
            imageView.imageScaling = .scaleNone
            windowDropPanel?.contentView?.addSubview(imageView)
            windowDropPreviewImage = imageView
        }
        windowDropPreviewImage?.image = image
        windowDropPreviewImage?.frame = NSRect(
            x: frame.minX - clipped.minX, y: frame.minY - clipped.minY,
            width: frame.width, height: frame.height
        )
        windowDropPreviewImage?.isHidden = false
        windowDropPanel?.displayIfNeeded()
    }

    private func paneDropIndex(at screenPoint: NSPoint) -> Int? {
        guard !hasSinglePane, !tabRowContains(screenPoint), let window else { return nil }
        let point = stage.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        return gridAreas.firstIndex { $0.frame.contains(point) }
    }

    private func highlightPane(_ index: Int?) {
        guard paneDropOverlay?.cellIndex != index else { return }
        paneDropOverlay?.removeFromSuperview()
        paneDropOverlay = nil
        if let index {
            let area = gridAreas[index]
            let overlay = WorkspaceTabDropOverlay(chrome: self, cellIndex: index, frame: area.bounds)
            area.addSubview(overlay)
            paneDropOverlay = overlay
            // The managed window may be above the backdrop. Its siblings still show through their apertures.
            window?.orderFrontRegardless()
        }
        refreshCoverage()
    }

    func dismissPaneDropOverlay(_ overlay: WorkspaceTabDropOverlay) {
        if paneDropOverlay === overlay { highlightPane(nil) }
    }

    func hideExternalTabTargets() {
        hideIncomingTabMarker()
        if dragSource == nil { highlightPane(nil) }
    }

    func tabInsertionIndex(at screenPoint: NSPoint) -> Int {
        layoutSubtreeIfNeeded()
        let realTabs = tabs.arrangedSubviews.filter { $0 !== windowDropPreview }
        guard let toolbarWindow = toolbar.window else { return realTabs.count }
        let point = tabs.convert(toolbarWindow.convertPoint(fromScreen: screenPoint), from: nil)
        if tabBarPosition.isVertical {
            let visibleTabs = realTabs.filter { !$0.isHidden }
            let index = WindowGeometry.tabInsertionIndex(
                at: -point.y,
                tabFrames: visibleTabs.map { NSRect(x: -$0.frame.maxY, y: 0, width: $0.frame.height, height: 0) },
                visibleMinX: -tabs.visibleRect.maxY, visibleMaxX: -tabs.visibleRect.minY
            )
            return index < visibleTabs.count ? realTabs.firstIndex(of: visibleTabs[index]) ?? realTabs.count
                : realTabs.count
        }
        let row = tabs.row(at: point.y)
        let rowTabs = row.filter { $0 !== windowDropPreview }
        let index = WindowGeometry.tabInsertionIndex(
            at: point.x, tabFrames: rowTabs.map(\.frame),
            visibleMinX: tabs.visibleRect.minX, visibleMaxX: tabs.visibleRect.maxX
        )
        if index < rowTabs.count { return realTabs.firstIndex(of: rowTabs[index]) ?? realTabs.count }
        return rowTabs.last.flatMap { realTabs.firstIndex(of: $0).map { $0 + 1 } } ?? realTabs.count
    }

    func tabRowContains(_ screenPoint: NSPoint) -> Bool {
        guard let toolbarWindow = toolbar.window,
              autoHideTabBar ? autoHiddenToolbarVisible : true,
              toolbarWindow.frame.contains(screenPoint)
        else { return false }
        let point = tabScroll.convert(toolbarWindow.convertPoint(fromScreen: screenPoint), from: nil)
        if tabBarPosition.isVertical {
            return point.x >= tabScroll.bounds.minX && point.x <= tabScroll.bounds.maxX
        }
        return point.y >= tabScroll.bounds.minY && point.y <= tabScroll.bounds.maxY
    }

    /// Whether the dragged tab, from this or another workspace's tab bar, can be put into a pane.
    private static func canPlaceInPane(_ source: NSButton?) -> Bool {
        guard let button = source as? WorkspaceTabButton, let owner = button.chrome,
              owner.tabSizing.indices.contains(button.tag)
        else { return true }
        return owner.canPlaceTabInPane?(owner.tabSizing[button.tag].id) ?? true
    }

    private func paneDropIndex(at screenPoint: NSPoint, for source: NSButton?) -> Int? {
        Self.canPlaceInPane(source) ? paneDropIndex(at: screenPoint) : nil
    }

    @discardableResult
    func completeTabDrop(pasteboard: NSPasteboard, source: NSButton?, screenPoint: NSPoint) -> Bool {
        guard window != nil else { return false }
        if let cell = paneDropIndex(at: screenPoint, for: source) {
            return performTabDrop(pasteboard: pasteboard, source: source, cell: cell)
        }
        return performTabReorder(pasteboard: pasteboard, source: source, screenPoint: screenPoint)
    }

    private func showIncomingTabMarker(at screenPoint: NSPoint) {
        guard let window else { return }
        removeWindowDropPreview()
        guard hasSinglePane || toolbarScreenFrame?.contains(screenPoint) == true || !window.frame.contains(screenPoint)
        else {
            hideIncomingTabMarker()
            return
        }
        showInsertionMarker(at: screenPoint, color: .controlAccentColor)
    }

    /// The visible control before the tabs; an empty tab bar's insertion line goes just past it.
    private var emptyTabBarAnchor: NSRect? {
        [workspaceButton, titlebarControls].first { !$0.isHidden }.map { toolbar.convert($0.bounds, from: $0) }
    }

    private func showInsertionMarker(at screenPoint: NSPoint, color: NSColor) {
        guard let toolbarWindow = toolbar.window else { return }
        let index = tabInsertionIndex(at: screenPoint)
        let barRect = toolbar.bounds
        let stripRect =
            tabs.arrangedSubviews.isEmpty
                ? toolbar.bounds
                : toolbar.convert(tabScroll.contentView.bounds, from: tabScroll.contentView)
        if tabBarPosition.isVertical {
            let frames = tabs.arrangedSubviews.map { toolbar.convert($0.frame, from: tabs) }
            let y = WindowGeometry.tabInsertionLineX(
                index: index,
                tabFrames: frames.map { NSRect(x: -$0.maxY, y: 0, width: $0.height, height: 0) },
                emptyX: -(emptyTabBarAnchor?.minY ?? toolbar.bounds.maxY) + 6,
                visibleMinX: -stripRect.maxY, visibleMaxX: -stripRect.minY, lineWidth: 3
            )
            let marker = NSRect(x: stripRect.minX, y: -y - 3, width: stripRect.width, height: 3)
            showDropFeedback(frame: toolbarWindow.convertToScreen(toolbar.convert(marker, to: nil)), color: color)
            addButton.contentTintColor = nil
            return
        }
        let point = tabs.convert(toolbarWindow.convertPoint(fromScreen: screenPoint), from: nil)
        let row = tabs.row(at: point.y)
        let frames = row.map { toolbar.convert($0.frame, from: tabs) }
        let x = WindowGeometry.tabInsertionLineX(
            index: index - row.startIndex, tabFrames: frames,
            emptyX: (emptyTabBarAnchor?.maxX ?? toolbar.edgeInsets.left) + 6,
            visibleMinX: stripRect.minX, visibleMaxX: stripRect.maxX, lineWidth: 3
        )
        let markerHeight = metrics.titleHeight
        let markerRect = NSRect(
            x: x, y: (frames.first?.midY ?? barRect.midY) - markerHeight / 2, width: 3, height: markerHeight
        )
        let frame = toolbarWindow.convertToScreen(toolbar.convert(markerRect, to: nil))
        showDropFeedback(frame: frame, color: color)
        addButton.contentTintColor = nil
    }

    private func showDropFeedback(frame: NSRect, color: NSColor, message: String? = nil) {
        if windowDropPanel == nil {
            let panel = NSPanel(
                contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false
            )
            panel.title = L("ウィンドウを追加")
            panel.level = .floating
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.isExcludedFromWindowsMenu = true
            panel.collectionBehavior = [.transient, .ignoresCycle]
            panel.isOpaque = false
            panel.hasShadow = false
            windowDropPanel = panel
        }
        windowDropPanel?.backgroundColor = color
        windowDropPanel?.setFrame(frame, display: false)
        windowDropPreviewImage?.isHidden = true
        if let message {
            if windowDropLabel == nil {
                let label = NSTextField(labelWithString: "")
                label.font = .systemFont(ofSize: 13, weight: .semibold)
                label.textColor = .white
                label.alignment = .center
                label.lineBreakMode = .byTruncatingTail
                windowDropPanel?.contentView?.addSubview(label)
                windowDropLabel = label
            }
            windowDropLabel?.frame = NSRect(origin: .zero, size: frame.size).insetBy(dx: 8, dy: 6)
            windowDropLabel?.stringValue = message
            windowDropLabel?.isHidden = false
        } else {
            windowDropLabel?.isHidden = true
        }
        windowDropPanel?.contentView?.displayIfNeeded()
        windowDropPanel?.displayIfNeeded()
        windowDropPanel?.orderFrontRegardless()
    }

    private func hideIncomingTabMarker() {
        hideWindowDropTarget()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard acceptsTabDrag(pasteboard: sender.draggingPasteboard, source: sender.draggingSource as? NSButton),
              let destination = sender.draggingDestinationWindow
        else { return [] }
        let point = destination.convertPoint(toScreen: sender.draggingLocation)
        _ = updateFloatingTab(
            pasteboard: sender.draggingPasteboard, source: sender.draggingSource as? NSButton,
            screenPoint: point
        )
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        hideIncomingTabMarker()
        highlightPane(nil)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        acceptsTabDrag(pasteboard: sender.draggingPasteboard, source: sender.draggingSource as? NSButton)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let destination = sender.draggingDestinationWindow else { return false }
        let point = destination.convertPoint(toScreen: sender.draggingLocation)
        return completeTabDrop(
            pasteboard: sender.draggingPasteboard, source: sender.draggingSource as? NSButton,
            screenPoint: point
        )
    }

    func beginTabDrag(
        source: NSButton, token: String, anchor: NSPoint? = nil, previewImage: NSImage? = nil,
        reordersOnly: Bool = false
    ) {
        endCloseSizing()
        endTabDrag()
        guard let group = source.superview as? WorkspaceTabGroup,
              let index = tabs.arrangedSubviews.firstIndex(of: group)
        else { return }
        appTabChooser?.close()
        group.clearHover()
        let frame = group.frame
        dragSource = source
        dragToken = token
        dragReordersOnly = reordersOnly
        dragInitialOrder = orderedTabTags()
        let sourceAnchor = anchor ?? NSPoint(x: source.bounds.midX, y: source.bounds.midY)
        dragAnchorX = tabs.convert(sourceAnchor, from: source).x - frame.minX
        dragAnchorY = tabs.convert(sourceAnchor, from: source).y - frame.minY
        dragAnchorInGroup = source.convert(sourceAnchor, to: group)
        dragPreviewImage = previewImage ?? makeTabDragPreview(for: group)
        let placeholder = NSView(frame: frame)
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            placeholder.widthAnchor.constraint(equalToConstant: frame.width),
            placeholder.heightAnchor.constraint(equalToConstant: frame.height),
        ])
        tabs.removeArrangedSubview(group)
        tabs.insertArrangedSubview(placeholder, at: index)
        tabs.addSubview(group, positioned: .above, relativeTo: nil)
        group.translatesAutoresizingMaskIntoConstraints = true
        group.isFloating = true
        group.frame = frame
        group.layer?.shadowOpacity = 0.25
        group.layer?.shadowRadius = 8
        isPaneTabDrag = false
        dragGroup = group
        dragPlaceholder = placeholder
        layoutSubtreeIfNeeded()
        // A tab of an inactive workspace can be dragged with the first click, before WindowDock is active.
        window?.orderFrontRegardless()
        window?.displayIfNeeded()
        CATransaction.flush()
        if !reordersOnly { onTabDragBegin?(source.tag, token, source) }
    }

    /// A window listed under its app's icon drags like its own hidden tab: into a pane, to another workspace or out
    /// of the workspace. Dropped on the tab bar, it stays where it was. Combined tabs only move along the bar, which
    /// their shared icon does for them.
    private func configureListedTabDrag(_ button: WorkspaceTabButton, for id: UUID) {
        guard tabItems[id]?.paneGroup != true else { return }
        button.onDragBegin = { [weak self] listed, token, anchor, image in
            guard let self, let source = self.tabSizing.first(where: { $0.id == id })?.select else { return }
            self.beginListedTabDrag(source: source, token: token, anchor: listed.convert(anchor, to: listed.superview),
                                    previewImage: image)
            listed.onDragEnd = { [weak self] board, point, cancelled in
                self?.onTabDragEnd?(token, board, point, cancelled)
                self?.finishTabDrag(commit: false)
            }
        }
        button.onDragMove = { [weak self] board, point in
            guard let self, let token = self.dragToken, let source = self.dragSource else { return }
            if let route = self.onTabDragMove {
                route(token, board, source, point)
            } else {
                self.updateFloatingTab(pasteboard: board, source: source, screenPoint: point)
            }
        }
    }

    private func beginListedTabDrag(source: NSButton, token: String, anchor: NSPoint, previewImage: NSImage) {
        endCloseSizing()
        endTabDrag()
        appTabChooser?.close()
        dragSource = source
        dragToken = token
        dragInitialOrder = orderedTabTags()
        dragAnchorInGroup = anchor
        dragPreviewImage = previewImage
        onTabDragBegin?(source.tag, token, source)
    }

    func endTabDrag(at destination: Int? = nil) {
        if let group = dragGroup, let placeholder = dragPlaceholder {
            let originalIndex =
                dragInitialOrder?.firstIndex(of: dragSource?.tag ?? -1)
                    ?? tabs.arrangedSubviews.firstIndex(of: placeholder)
                    ?? tabs.arrangedSubviews.count - 1
            let index = max(0, min(destination ?? originalIndex, tabs.arrangedSubviews.count - 1))
            tabs.removeArrangedSubview(placeholder)
            placeholder.removeFromSuperview()
            group.translatesAutoresizingMaskIntoConstraints = false
            group.isFloating = false
            group.layer?.shadowOpacity = 0
            group.layer?.shadowRadius = 0
            group.alphaValue = 1
            tabs.insertArrangedSubview(group, at: index)
        } else if let group = dragGroup {
            group.isFloating = false
            group.layer?.shadowOpacity = 0
            group.layer?.shadowRadius = 0
            group.alphaValue = 1
        }
        dragSource = nil
        dragGroup = nil
        dragPlaceholder = nil
        dragToken = nil
        dragReordersOnly = false
        dragInitialOrder = nil
        dragAnchorX = 0
        dragAnchorY = 0
        dragAnchorInGroup = .zero
        dragPreviewImage = nil
        isPaneTabDrag = false
        tabDragPreviewPanel?.orderOut(nil)
        highlightPane(nil)
        needsLayout = true
        refreshCoverage()
    }

    private func orderedTabTags() -> [Int] {
        tabs.arrangedSubviews.compactMap { group in
            if group === dragPlaceholder { return dragSource?.tag }
            return (group as? NSStackView)?.arrangedSubviews.compactMap { $0 as? WorkspaceTabButton }.first?.tag
        }
    }

    private func finishTabDrag(commit: Bool = false) {
        guard let dragSource else { return }
        let order = orderedTabTags()
        guard commit, order != dragInitialOrder else { return endTabDrag() }
        var reordered = order
        if groupsTabsByApp {
            let visible = order.filter { !tabSizing[$0].view.isHidden }
            guard visible != tabSizing.indices.filter({ !tabSizing[$0].view.isHidden }) else { return endTabDrag() }
            let neighbor = visible.drop(while: { $0 != dragSource.tag }).dropFirst().first
            reordered = TabApplicationOrder.movingIcon(at: dragSource.tag, before: neighbor,
                                                       groups: tabSizing.map { tabItems[$0.id]?.iconGroup })
        }
        endTabDrag(at: order.firstIndex(of: dragSource.tag))
        onReorderTabs?(reordered)
    }

    func acceptsTabDrag(pasteboard: NSPasteboard, source: NSButton?) -> Bool {
        guard let token = pasteboard.string(forType: workspaceTabDragType) else { return false }
        if let dragSource, let source, source === dragSource { return token == dragToken }
        return acceptsExternalTab?(token, source) == true
    }

    @discardableResult
    func updateFloatingTab(pasteboard: NSPasteboard, source: NSButton?, screenPoint: NSPoint) -> Bool {
        if let token = pasteboard.string(forType: workspaceTabDragType),
           acceptsExternalTab?(token, source) == true
        {
            (source as? WorkspaceTabButton)?.chrome?.showDetachedTab(at: screenPoint)
            highlightPane(paneDropIndex(at: screenPoint, for: source))
            showIncomingTabMarker(at: screenPoint)
            return true
        }
        guard acceptsTabDrag(pasteboard: pasteboard, source: source), window != nil else { return false }
        guard let dragGroup else {
            // A window dragged out of its app icon's list has no tab of its own to move along the bar.
            highlightPane(tabRowContains(screenPoint) ? nil : paneDropIndex(at: screenPoint, for: source))
            showTabDragPreview(at: screenPoint)
            return true
        }
        highlightPane(dragReordersOnly ? nil : paneDropIndex(at: screenPoint, for: source))
        if tabRowContains(screenPoint) || dragReordersOnly {
            enterTabReorderMode()
        } else {
            enterPaneTabDragMode()
            showTabDragPreview(at: screenPoint)
            return true
        }
        tabDragPreviewPanel?.orderOut(nil)
        guard let toolbarWindow = tabs.window else { return false }
        let pointInTabs = tabs.convert(toolbarWindow.convertPoint(fromScreen: screenPoint), from: nil)
        var frame = dragGroup.frame
        if tabBarPosition.isVertical {
            frame.origin.y = pointInTabs.y - dragAnchorY
        } else {
            frame.origin.x = pointInTabs.x - dragAnchorX
            if tabs.secondRow != nil { frame.origin.y = pointInTabs.y - dragAnchorY }
        }
        dragGroup.frame = frame
        guard let placeholder = dragPlaceholder else { return true }
        let row = tabs.row(at: pointInTabs.y)
        let target: NSView?
        if tabs.secondRow != nil {
            target = row.min { abs($0.frame.midX - frame.midX) < abs($1.frame.midX - frame.midX) }
        } else {
            guard let index = row.firstIndex(of: placeholder) else { return true }
            func coordinate(_ frame: NSRect) -> CGFloat {
                tabBarPosition.isVertical ? -frame.midY : frame.midX
            }
            let center = coordinate(frame)
            target = row[..<index].first { center < coordinate($0.frame) }
                ?? row[(index + 1)...].last { center > coordinate($0.frame) }
        }
        if let target, target !== placeholder, let slot = tabs.arrangedSubviews.firstIndex(of: target) {
            moveDragPlaceholder(placeholder, to: slot)
        }
        return true
    }

    private func makeTabDragPreview(for group: NSView) -> NSImage {
        let image = NSImage(size: group.bounds.size)
        if let bitmap = group.bitmapImageRepForCachingDisplay(in: group.bounds) {
            group.cacheDisplay(in: group.bounds, to: bitmap)
            image.addRepresentation(bitmap)
        }
        return image
    }

    private func showDetachedTab(at screenPoint: NSPoint) {
        highlightPane(nil)
        enterPaneTabDragMode()
        showTabDragPreview(at: screenPoint)
    }

    private func showTabDragPreview(at screenPoint: NSPoint) {
        guard let image = dragPreviewImage else { return }
        if tabDragPreviewPanel == nil {
            let frame = NSRect(origin: .zero, size: image.size)
            let panel = NSPanel(
                contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false
            )
            panel.level = .floating
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.isExcludedFromWindowsMenu = true
            panel.collectionBehavior = [.transient, .ignoresCycle]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            let imageView = NSImageView(frame: frame)
            imageView.image = image
            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.autoresizingMask = [.width, .height]
            panel.contentView?.addSubview(imageView)
            tabDragPreviewPanel = panel
            tabDragPreviewImageView = imageView
        }
        tabDragPreviewImageView?.image = image
        tabDragPreviewImageView?.frame = NSRect(origin: .zero, size: image.size)
        tabDragPreviewPanel?.setContentSize(image.size)
        tabDragPreviewPanel?.setFrameOrigin(
            NSPoint(
                x: screenPoint.x - dragAnchorInGroup.x,
                y: screenPoint.y - dragAnchorInGroup.y
            )
        )
        tabDragPreviewPanel?.orderFront(nil)
    }

    private func enterPaneTabDragMode() {
        guard !isPaneTabDrag, let group = dragGroup, let placeholder = dragPlaceholder else { return }
        let index =
            dragInitialOrder?.firstIndex(of: dragSource?.tag ?? -1)
                ?? tabs.arrangedSubviews.firstIndex(of: placeholder)
                ?? tabs.arrangedSubviews.count - 1
        tabs.removeArrangedSubview(placeholder)
        placeholder.removeFromSuperview()
        group.translatesAutoresizingMaskIntoConstraints = false
        group.isFloating = false
        group.layer?.shadowOpacity = 0
        group.layer?.shadowRadius = 0
        group.alphaValue = 0.4
        tabs.insertArrangedSubview(group, at: max(0, min(index, tabs.arrangedSubviews.count)))
        dragPlaceholder = nil
        isPaneTabDrag = true
    }

    private func enterTabReorderMode() {
        guard isPaneTabDrag, let group = dragGroup,
              let index = tabs.arrangedSubviews.firstIndex(of: group)
        else { return }
        let frame = group.frame
        let placeholder = NSView(frame: frame)
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            placeholder.widthAnchor.constraint(equalToConstant: frame.width),
            placeholder.heightAnchor.constraint(equalToConstant: frame.height),
        ])
        tabs.removeArrangedSubview(group)
        tabs.insertArrangedSubview(placeholder, at: index)
        tabs.addSubview(group, positioned: .above, relativeTo: nil)
        group.translatesAutoresizingMaskIntoConstraints = true
        group.isFloating = true
        group.alphaValue = 1
        group.layer?.shadowOpacity = 0.25
        group.layer?.shadowRadius = 8
        group.frame = frame
        dragPlaceholder = placeholder
        isPaneTabDrag = false
    }

    private func moveDragPlaceholder(_ placeholder: NSView, to index: Int) {
        tabs.removeArrangedSubview(placeholder)
        tabs.insertArrangedSubview(placeholder, at: index)
        tabs.layoutSubtreeIfNeeded()
    }

    @discardableResult
    func performTabReorder(pasteboard: NSPasteboard, source: NSButton?, screenPoint: NSPoint) -> Bool {
        if let token = pasteboard.string(forType: workspaceTabDragType),
           acceptsExternalTab?(token, source) == true
        {
            let index = tabInsertionIndex(at: screenPoint)
            hideExternalTabTargets()
            return onExternalTabDrop?(token, source, index, nil) == true
        }
        guard acceptsTabDrag(pasteboard: pasteboard, source: source), dragSource != nil else { return false }
        _ = updateFloatingTab(pasteboard: pasteboard, source: source, screenPoint: screenPoint)
        finishTabDrag(commit: true)
        return true
    }

    @discardableResult
    func performTabDrop(pasteboard: NSPasteboard, source: NSButton?, cell: Int) -> Bool {
        guard Self.canPlaceInPane(source) else { return false }
        if let token = pasteboard.string(forType: workspaceTabDragType),
           acceptsExternalTab?(token, source) == true, gridAreas.indices.contains(cell)
        {
            hideExternalTabTargets()
            return onExternalTabDrop?(token, source, nil, cell) == true
        }
        guard acceptsTabDrag(pasteboard: pasteboard, source: source),
              gridAreas.indices.contains(cell), let dragSource
        else { return false }
        let tag = dragSource.tag
        let order = orderedTabTags()
        let changed = order != dragInitialOrder
        let destination = changed ? order.firstIndex(of: tag) : nil
        endTabDrag(at: destination)
        onMoveTab?(tag, cell)
        if changed { onReorderTabs?(order) }
        return true
    }

    /// `listed` gives the windows of an app's chooser when the menu is for one of them: its left and right are then
    /// the app's windows listed before and after it.
    private func tabContextMenu(for button: NSButton, listed: [UUID]? = nil) -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        let tab = tabSizing.indices.contains(button.tag) ? tabItems[tabSizing[button.tag].id] : nil
        func addTabCommand(_ title: String, _ action: Selector?, for id: UUID) {
            let item = menu.addItem(withTitle: L(title), action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = id
        }
        if let tab {
            addTabCommand("このタブを選択", #selector(selectTabFromMenu(_:)), for: tab.id)
            if tab.hasManagedWindow {
                addTabCommand("タブ名を変更…", #selector(renameTab(_:)), for: tab.id)
                addTabCommand("ウィンドウ名に戻す", tab.hasCustomName ? #selector(resetTabName(_:)) : nil, for: tab.id)
            }
            menu.addItem(.separator())
        }
        if tab?.paneGroup == true {
            let ungroup = menu.addItem(
                withTitle: L("タブのまとめを解除"), action: #selector(ungroupTabFromMenu(_:)), keyEquivalent: ""
            )
            ungroup.target = self
            ungroup.tag = button.tag
        } else {
            addPaneItems(to: menu, for: button)
        }
        if let send = sendTabMenuItem?(button.tag) { menu.addItem(send) }
        if let tab, tab.hasManagedWindow {
            menu.addItem(.separator())
            let pin = menu.addItem(
                withTitle: L("タブを固定"),
                action: #selector(setTabPinFromMenu(_:)),
                keyEquivalent: ""
            )
            pin.target = self
            pin.state = tab.tabPinned ? .on : .off
            pin.representedObject = TabPinRequest(id: tab.id, pinned: !tab.tabPinned)
        }
        if let items = autoGroupMenuItems?(button.tag), !items.isEmpty {
            menu.addItem(.separator())
            items.forEach(menu.addItem)
        }
        menu.addItem(.separator())
        let count = tabSizing.count
        let all = IndexSet(integersIn: 0 ..< count)
        let own = all.intersection(IndexSet(integer: button.tag))
        func addRelease(_ title: String, _ indexes: IndexSet, closeWindows: Bool) {
            let item = NSMenuItem(
                title: L(title), action: indexes.isEmpty ? nil : #selector(releaseTabsFromMenu(_:)), keyEquivalent: ""
            )
            item.target = self
            item.representedObject = TabReleaseRequest(
                ids: indexes.map { tabSizing[$0].id },
                closeWindows: closeWindows
            )
            menu.addItem(item)
        }
        let others = all.subtracting(own)
        var right = IndexSet(integersIn: min(button.tag + 1, count) ..< count)
        var left = IndexSet(integersIn: 0 ..< min(button.tag, count))
        if let listed, let tab, let position = listed.firstIndex(of: tab.id) {
            func indexes(_ ids: ArraySlice<UUID>) -> IndexSet {
                IndexSet(ids.compactMap { id in tabSizing.firstIndex { $0.id == id } })
            }
            right = indexes(listed[(position + 1)...])
            left = indexes(listed[..<position])
        }
        addRelease("タブを解除", own, closeWindows: false)
        addRelease("他のタブをすべて解除", others, closeWindows: false)
        addRelease("右側のタブを解除", right, closeWindows: false)
        addRelease("左側のタブを解除", left, closeWindows: false)
        addRelease("すべてのタブを解除", all, closeWindows: false)
        menu.addItem(.separator())
        addRelease("ウィンドウを閉じる", own, closeWindows: true)
        addRelease("他のタブのウィンドウをすべて閉じる", others, closeWindows: true)
        addRelease("右側のタブのウィンドウを閉じる", right, closeWindows: true)
        addRelease("左側のタブのウィンドウを閉じる", left, closeWindows: true)
        addRelease("すべてのタブのウィンドウを閉じる", all, closeWindows: true)
        return menu
    }

    @objc private func setTabPinFromMenu(_ item: NSMenuItem) {
        guard let request = item.representedObject as? TabPinRequest else { return }
        onSetTabPinned?(request.id, request.pinned)
    }

    @objc private func selectTabFromMenu(_ item: NSMenuItem) {
        if let id = item.representedObject as? UUID { onSelectTab?(id) }
    }

    @objc private func renameTab(_ item: NSMenuItem) {
        if let id = item.representedObject as? UUID { onRenameTab?(id) }
    }

    @objc private func resetTabName(_ item: NSMenuItem) {
        if let id = item.representedObject as? UUID { onResetTabName?(id) }
    }

    private func addPaneItems(to menu: NSMenu, for button: NSButton) {
        let move = NSMenuItem(title: L("配置を入れ替え"), action: nil, keyEquivalent: "")
        let destinations = NSMenu()
        // Without destinations the item has neither a submenu nor an action, so it is disabled.
        for index in gridAreas.indices where Self.canPlaceInPane(button) {
            let row = index / gridSize.columns + 1
            let column = index % gridSize.columns + 1
            let title = stage.customLayout == nil ? L("%d行 %d列", row, column) : L("ペイン %d", index + 1)
            let item = NSMenuItem(title: title, action: #selector(moveTabFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.representedObject = WorkspaceTabMoveItem(button)
            destinations.addItem(item)
        }
        move.submenu = destinations.items.isEmpty ? nil : destinations
        menu.addItem(move)
        if let pane = paneForTab?(button.tag) {
            let item = menu.addItem(withTitle: L("ペイン"), action: nil, keyEquivalent: "")
            item.submenu = paneMenu(for: pane)
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        // Only the top-level menu decides: a submenu can close while its parent stays open.
        guard menu.supermenu == nil else { return }
        appTabChooser?.isMenuTracking = true
        onToolbarMenuTracking?(true)
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu.supermenu == nil else { return }
        appTabChooser?.isMenuTracking = false
        onToolbarMenuTracking?(false)
    }

    @objc private func releaseTabsFromMenu(_ item: NSMenuItem) {
        guard let request = item.representedObject as? TabReleaseRequest else { return }
        onReleaseTabs?(request)
    }

    @objc private func moveTabFromMenu(_ item: NSMenuItem) {
        guard let button = (item.representedObject as? WorkspaceTabMoveItem)?.button,
              gridAreas.indices.contains(item.tag)
        else { return }
        onMoveTab?(button.tag, item.tag)
    }

    func clearTabs() {
        endCloseSizing()
        endTabDrag()
        removeWindowDropPreview()
        dismissAppTabChooser()
        NSLayoutConstraint.deactivate(tabSizing.map(\.constraint))
        tabSizing.removeAll()
        tabItems.removeAll()
        groupedApplicationTabs = [:]
        for view in tabs.arrangedSubviews {
            tabs.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        maximumTabWidth.constant = 0
        preferredTabWidth.constant = 0
        tabScroll.isHidden = true
        tabScroll.contentView.scroll(to: .zero)
        setSecondRow(nil)
    }

    private func tabBarFrame(of view: NSView) -> CGRect? {
        guard let layer = view.layer, let bar = toolbar.layer else { return nil }
        if let current = layer.presentation(), let root = bar.presentation() {
            return current.convert(current.bounds, to: root)
        }
        return layer.convert(layer.bounds, to: bar)
    }

    /// Animate the visual frame only. AppKit already has the final layout and hit targets.
    private func animateTabEntryLayout(_ view: NSView, from oldFrame: CGRect?) {
        guard let layer = view.layer, let parent = layer.superlayer, let bar = toolbar.layer else { return }
        let end = layer.frame
        guard !end.isEmpty else { return }
        let start = oldFrame.map { parent.convert($0, from: bar) }
            ?? end.insetBy(dx: end.width * 0.065, dy: end.height * 0.065)
        guard !start.isEmpty, start != end else { return }
        // AppKit layer anchors aren't necessarily centered. Keep a new tab centered throughout the pop.
        let transform = CGAffineTransform(
            a: start.width / end.width, b: 0, c: 0, d: start.height / end.height,
            tx: start.minX - end.minX + layer.anchorPoint.x * (start.width - end.width),
            ty: start.minY - end.minY + layer.anchorPoint.y * (start.height - end.height)
        )
        let motion = CABasicAnimation(keyPath: "transform")
        motion.duration = 0.18
        motion.timingFunction = CAMediaTimingFunction(name: .easeOut)
        motion.fromValue = CATransform3DMakeAffineTransform(transform)
        motion.toValue = CATransform3DIdentity
        layer.add(motion, forKey: "tabEntryLayout")
        if oldFrame == nil {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.duration = motion.duration
            fade.fromValue = 0
            fade.toValue = 1
            layer.add(fade, forKey: "tabEntryOpacity")
        }
    }

    @discardableResult
    func setTabs(_ items: [WorkspaceTabItem]) -> [Tab] {
        let oldIDs = tabSizing.map(\.id)
        let ids = items.map(\.id)
        let remaining = Set(ids)
        if oldIDs != ids {
            let onlyRemoved = !ids.isEmpty && ids == oldIDs.filter(remaining.contains) && ids.count < oldIDs.count
            // Closing the rightmost tab resizes at once, which slides the new last × under the pointer.
            let removedLast = oldIDs.last.map { !remaining.contains($0) } == true
            if onlyRemoved, !removedLast, pointerInToolbar, !tabBarPosition.isVertical,
               dragSource == nil, windowDropPreview == nil {
                if closeSizing == nil {
                    // Keep the scroll range and the name width as well as the slots: either could move the next ×.
                    let constraints = [
                        tabs.widthAnchor.constraint(greaterThanOrEqualToConstant: tabs.bounds.width),
                        workspaceButton.widthAnchor.constraint(equalToConstant: workspaceButton.frame.width),
                    ]
                    NSLayoutConstraint.activate(constraints)
                    closeSizing = (constraints, bounds.size)
                }
            } else {
                endCloseSizing()
            }
        }
        let animate = Set(oldIDs) != remaining && toolbar.window?.isVisible == true
            && dragSource == nil && windowDropPreview == nil && !NSWorkspace.shared
            .accessibilityDisplayShouldReduceMotion
        if dragSource != nil { endTabDrag() }
        removeWindowDropPreview()
        if animate { toolbar.superview?.layoutSubtreeIfNeeded() }
        let old = Dictionary(uniqueKeysWithValues: tabSizing.map { ($0.id, $0) })
        let entering = animate && ids.contains { old[$0] == nil }
        let oldFrames = entering ? old.compactMapValues { tabBarFrame(of: $0.view) } : [:]
        let oldPlus = entering ? tabBarFrame(of: addButton) : nil
        for tab in tabSizing where !remaining.contains(tab.id) {
            tabs.removeArrangedSubview(tab.view)
            tab.view.removeFromSuperview()
            tabItems.removeValue(forKey: tab.id)
        }
        tabSizing = items.enumerated().map { index, item in
            let tab = old[item.id] ?? makeTab(id: item.id)
            configure(tab, for: item)
            if tab.view.superview !== tabs || tabs.arrangedSubviews[index] !== tab.view {
                if tab.view.superview === tabs { tabs.removeArrangedSubview(tab.view) }
                tabs.insertArrangedSubview(tab.view, at: index)
            }
            return tab
        }
        updateSharedTabAppearance()
        tabScroll.isHidden = items.isEmpty
        if items.isEmpty {
            setSecondRow(nil)
            preferredTabWidth.constant = 0
            maximumTabWidth.constant = 0
            tabScroll.contentView.scroll(to: .zero)
        } else {
            updateTabWidths()
            fitCloseSizingViewport()
        }
        if groupsTabsByApp {
            refreshApplicationTabGroups()
        } else {
            updateSharedTabAppearance()
        }
        if entering {
            toolbar.superview?.layoutSubtreeIfNeeded()
            if let selected = items.firstIndex(where: \.selected) {
                tabs.scrollToVisible(tabSizing[selected].view.frame)
            }
            // AppKit installs the backing layers of newly inserted stack views on its display pass.
            // Prepare them before adding the pop, without committing the transaction in between.
            toolbar.window?.displayIfNeeded()
            for tab in tabSizing { animateTabEntryLayout(tab.view, from: oldFrames[tab.id]) }
            if let oldPlus { animateTabEntryLayout(addButton, from: oldPlus) }
        } else if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                context.allowsImplicitAnimation = true
                toolbar.superview?.layoutSubtreeIfNeeded()
            }
        }
        return tabSizing
    }

    /// Updates the current tabs in place. Unlike `setTabs`, it keeps a tab drag going and doesn't animate.
    func updateTabs(_ items: [WorkspaceTabItem]) {
        guard items.map(\.id) == tabSizing.map(\.id) else { return }
        for (tab, item) in zip(tabSizing, items) { configure(tab, for: item) }
        if groupsTabsByApp {
            refreshApplicationTabGroups()
        } else {
            updateSharedTabAppearance()
            if showsTabPanda { updateTabWidths() }
        }
    }

    func updateSpringLoad(at screenPoint: NSPoint, pasteboard: NSPasteboard) {
        for tab in tabSizing {
            tab.view.updateSpringLoad(at: screenPoint, pasteboard: pasteboard)
        }
    }

    @discardableResult
    func appendTab(
        id: UUID = UUID(), title: String, toolTip: String? = nil, icon: NSImage? = nil, selected: Bool,
        displayed: Bool = false,
        pinned: Bool = false, tabSwitchTarget: Bool = false, playingAudio: Bool = false
    ) -> Tab {
        endCloseSizing()
        let tab = makeTab(id: id)
        configure(tab, for: WorkspaceTabItem(id: id, title: title, toolTip: toolTip, icon: icon, selected: selected,
                                             displayed: displayed, pinned: pinned, tabSwitchTarget: tabSwitchTarget,
                                             playingAudio: playingAudio))
        tabSizing.append(tab)
        tabs.addArrangedSubview(tab.view)
        updateSharedTabAppearance()
        tabScroll.isHidden = false
        updateTabWidths()
        needsLayout = true
        return tab
    }

    private func makeTab(id: UUID) -> Tab {
        let select = WorkspaceTabButton(title: "", target: nil, action: nil)
        select.chrome = self
        select.onDragBegin = { [weak self] button, token, anchor, image in
            guard let self else { return }
            let reordersOnly = self.tabItems[id]?.paneGroup == true
            self.beginTabDrag(
                source: button, token: token, anchor: anchor, previewImage: image, reordersOnly: reordersOnly
            )
            button.onDragEnd = { [weak self] board, point, cancelled in
                if reordersOnly {
                    self?.finishTabDrag(commit: !cancelled)
                    return
                }
                self?.onTabDragEnd?(token, board, point, cancelled)
                self?.finishTabDrag(commit: false)
            }
        }
        select.onDragMove = { [weak self, weak select] board, point in
            guard let self, let select, let token = self.dragToken else { return }
            if let route = self.onTabDragMove, !self.dragReordersOnly {
                route(token, board, select, point)
            } else {
                self.updateFloatingTab(pasteboard: board, source: select, screenPoint: point)
            }
        }
        select.registerForDraggedTypes([workspaceTabDragType])
        select.acceptsTabDrop = { [weak self] pasteboard, source in
            self?.acceptsTabDrag(pasteboard: pasteboard, source: source) == true
        }
        select.updateTabDrop = { [weak self] pasteboard, source, point in
            self?.updateFloatingTab(pasteboard: pasteboard, source: source, screenPoint: point) == true
        }
        select.performTabDrop = { [weak self] pasteboard, source, point in
            guard let self else { return false }
            return self.performTabReorder(pasteboard: pasteboard, source: source, screenPoint: point)
        }
        select.makeContextMenu = { [weak self, weak select] in
            guard let self, let select else { return NSMenu() }
            return self.tabContextMenu(for: select)
        }
        select.isBordered = false
        select.alignment = .left
        select.imageHugsTitle = true
        select.lineBreakMode = .byClipping
        let pin = Self.makeTabPinImage()
        let close = Self.makeTabCloseButton()
        let group = WorkspaceTabGroup(views: [select, close])
        group.distribution = .fill
        group.detachesHiddenViews = true
        close.alphaValue = 0
        group.onHover = { [weak self] isHovering in
            guard let self, let tab = self.tabSizing.first(where: { $0.id == id }) else { return }
            self.updateCloseButton(tab)
            tab.view.layoutSubtreeIfNeeded()
            if let members = self.appTabMembers(for: id) {
                guard isHovering, !tab.view.isHidden else { return }
                TabTitleHelp.shared.end(for: tab.view)
                if self.appTabChooser?.anchorID == id, self.isAppTabChooserShown { return }
                self.appTabChooser?.close()
                self.appTabChooser = ApplicationTabChooser(
                    anchorID: id, anchor: tab.view, items: members, closeTitle: self.tabCloseTitle,
                    closeOnActiveTab: self.showsCloseButtonOnActiveTab, iconUnderlay: self.chooserIconUnderlay,
                    onHover: { [weak self] in self?.onTabHover?($0, $1) },
                    onSelect: { [weak self] in self?.onSelectTab?($0) },
                    onRemove: { [weak self] id in
                        guard let self else { return }
                        self.onReleaseTabs?(TabReleaseRequest(ids: [id], closeWindows: self.closesWindowsOnRelease))
                    },
                    makeContextMenu: { [weak self] id in
                        guard let self, let tab = self.tabSizing.first(where: { $0.id == id }) else { return NSMenu() }
                        return self.tabContextMenu(for: tab.select, listed: self.appTabMembers(for: id)?.map(\.id))
                    },
                    configureDrag: { [weak self] button, id in self?.configureListedTabDrag(button, for: id) },
                    onScrollWheel: { [weak self] event, id in self?.handleTabScrollWheel(event, over: id) == true },
                    pointerLocation: self.tabPointerLocation
                )
            } else {
                self.onTabHover?(id, isHovering)
            }
        }
        group.onSpringLoad = { [weak select] in
            guard let select, let action = select.action else { return }
            select.sendAction(action, to: select.target)
        }
        group.onScrollWheel = { [weak self] event in self?.handleTabScrollWheel(event, over: id) == true }
        group.acceptsTabDrop = { [weak self] pasteboard, source in
            self?.acceptsTabDrag(pasteboard: pasteboard, source: source) == true
        }
        group.updateTabDrop = { [weak self] pasteboard, source, point in
            guard let self else { return false }
            return self.updateFloatingTab(pasteboard: pasteboard, source: source, screenPoint: point)
        }
        group.performTabDrop = { [weak self] pasteboard, source, point in
            guard let self else { return false }
            return self.performTabReorder(pasteboard: pasteboard, source: source, screenPoint: point)
        }
        group.spacing = metrics.titleSpacing
        group.edgeInsets = NSEdgeInsets(top: 0, left: metrics.leadingInset, bottom: 0, right: metrics.trailingInset)
        group.addSubview(pin, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            pin.trailingAnchor.constraint(equalTo: select.trailingAnchor),
            pin.topAnchor.constraint(equalTo: group.topAnchor, constant: 3),
        ])
        group.wantsLayer = true
        group.layer?.cornerRadius = 7
        group.layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        // Fix the whole tab, letting its title use the hidden × slot without moving adjacent tabs.
        let groupWidth = group.widthAnchor.constraint(equalToConstant: 200 + metrics.chromeWidth(showsClose: true))
        let titleHeight = select.heightAnchor.constraint(equalToConstant: metrics.titleHeight)
        let groupHeight = group.heightAnchor.constraint(equalToConstant: metrics.tabHeight)
        NSLayoutConstraint.activate([
            select.widthAnchor.constraint(greaterThanOrEqualToConstant: WindowGeometry.minimumTabContentWidth),
            groupWidth,
            titleHeight,
            groupHeight,
        ])
        return Tab(
            id: id, view: group, select: select, close: close, pin: pin, constraint: groupWidth,
            titleHeight: titleHeight, groupHeight: groupHeight
        )
    }

    private func applyMetrics(to tab: Tab) {
        let metrics = metrics
        tab.view.spacing = metrics.titleSpacing
        tab.view.edgeInsets = NSEdgeInsets(
            top: 0, left: metrics.leadingInset, bottom: 0, right: metrics.trailingInset
        )
        tab.titleHeight.constant = metrics.titleHeight
        tab.groupHeight.constant = metrics.tabHeight + tab.view.pandaRowHeight
    }

    private func refreshTabAppearance() {
        endTabDrag()
        endCloseSizing()
        reconfigureTabs()
        updateTabWidths()
        needsLayout = true
    }

    private func reconfigureTabs() {
        for tab in tabSizing {
            if let item = tabItems[tab.id] { configure(tab, for: item) }
        }
        updateAppTabChooser()
        updateSharedTabAppearance()
    }

    private func refreshApplicationTabGroups() {
        let items = groupsTabsByApp ? tabSizing.compactMap { tabItems[$0.id] } : []
        var groups = Dictionary(grouping: items.compactMap { item in item.iconGroup.map { ($0, item) } }, by: \.0)
            .mapValues { $0.map(\.1) }
        // A combined tab's windows stay listed with their applications' other windows, but can't be chosen there.
        for member in items.filter(\.paneGroup).flatMap(\.combinedMembers) {
            guard let application = member.applicationID else { continue }
            groups[.application(application)]?.append(member)
        }
        groupedApplicationTabs = groups
        var hidden = Set<UUID>()
        for items in groupedApplicationTabs.values {
            guard let representative = GroupedTabChoice.representative(of: items.map {
                GroupedTabChoice.Tab(id: $0.id, selected: $0.selected, displayed: $0.displayed, lastUse: $0.lastUse,
                                     available: !$0.inCombinedTab)
            }) else { continue }
            hidden.formUnion(items.lazy.map(\.id).filter { $0 != representative })
        }
        for tab in tabSizing {
            tab.view.isHidden = hidden.contains(tab.id)
            if let item = tabItems[tab.id] { configure(tab, for: item) }
        }
        updateAppTabChooser()
        tabs.invalidateArrangement()
        updateSharedTabAppearance()
        updateTabWidths()
        needsLayout = true
    }

    private func updateAppTabChooser() {
        guard let chooser = appTabChooser else { return }
        guard chooser.isShown, let members = appTabMembers(for: chooser.anchorID),
              tabSizing.contains(where: { $0.id == chooser.anchorID && !$0.view.isHidden }) else {
            dismissAppTabChooser()
            return
        }
        chooser.update(members, closeTitle: tabCloseTitle, iconUnderlay: chooserIconUnderlay)
    }

    private func appTabMembers(for id: UUID) -> [WorkspaceTabItem]? {
        tabItems[id]?.iconGroup.flatMap { groupedApplicationTabs[$0] }
    }

    /// Updates the appearance shared across tabs.
    private func updateSharedTabAppearance() {
        if showsTabPanda { tabs.needsLayout = true }
        updateTitlePrefixes()
        updateAppColors()
    }

    private func updateAppColors() {
        guard colorsTabsByApp else {
            appColorIndices = [:]
            for tab in tabSizing { tab.view.appColor = nil }
            return
        }
        var colors: [String: NSColor] = [:]
        if tabAppColorStyle == .icon {
            for tab in tabSizing {
                guard let item = tabItems[tab.id], let app = item.applicationID, colors[app] == nil,
                      let color = iconColor(of: item, app) else { continue }
                colors[app] = color
            }
        }
        let palette = Self.appColors
        appColorIndices = TabAppColor.assign(
            tabSizing.compactMap { tabItems[$0.id]?.applicationID }.filter { colors[$0] == nil },
            keeping: appColorIndices, paletteCount: palette.count
        )
        for (app, index) in appColorIndices { colors[app] = palette[index] }
        for tab in tabSizing {
            tab.view.appColor = tabItems[tab.id]?.applicationID.flatMap { colors[$0] }
        }
    }

    private func iconColor(of item: WorkspaceTabItem, _ app: String) -> NSColor? {
        if let color = appIconColors[app] { return color }
        // Without an icon, another tab of the application may still have one.
        guard let icon = item.icon ?? item.combinedWindows.lazy.compactMap(\.icon).first else { return nil }
        let color = IconColor.dominant(in: icon)?.tint.color
        appIconColors.updateValue(color, forKey: app)
        return color
    }

    private func updateTitlePrefixes() {
        let names = tabSizing.compactMap { tab -> (id: UUID, app: String, title: String)? in
            guard shortensCommonTabPrefixes, !showsTabIconsOnly, let item = tabItems[tab.id],
                  !item.tabPinned, !item.paneGroup, let app = item.applicationID else { return nil }
            return (item.id, app, String(item.title.dropFirst(item.titleLeadingText.count)))
        }
        var prefixes: [UUID: String] = [:]
        for group in Dictionary(grouping: names, by: \.app).values {
            let matches = TabTitlePrefix.sharedPrefixes(in: group.map(\.title))
            for name in group { prefixes[name.id] = matches[name.title] }
        }
        for tab in tabSizing {
            guard let cell = tab.select.cell as? WorkspaceTabButtonCell else { continue }
            let prefix = prefixes[tab.id] ?? ""
            if cell.commonTitlePrefix != prefix {
                cell.commonTitlePrefix = prefix
                tab.select.needsDisplay = true
            }
        }
    }

    private func updateCloseButton(_ tab: Tab) {
        guard let item = tabItems[tab.id] else { return }
        let visible = !item.tabPinned && (showsCloseButtonOnActiveTab ? item.selected : tab.view.isHovered)
        tab.close.alphaValue = visible ? 1 : 0
        tab.close.isHidden = item.tabPinned || (!visible && !tab.select.title.isEmpty)
    }

    private func configure(_ tab: Tab, for item: WorkspaceTabItem) {
        tabItems[tab.id] = item
        let select = tab.select
        let iconOnly = showsTabIconsOnly || item.tabPinned || groupsTabsByApp
        let hidesIcon = hidesTabIcons && !iconOnly
        let underlaysIcon = underlaysTabIcons && !iconOnly && !hidesIcon
        // A narrow vertical tab puts the panda below its icon instead.
        let pandaBeside = showsTabPanda && item.selected
            && (select.cell as? WorkspaceTabButtonCell)?.pandaBelow != true
        // A pinned tab isn't grouped and stays narrow, with the panda beside its icon as without grouping.
        let centeredGroup = groupsTabsByApp && !tabBarPosition.isVertical && !item.tabPinned
        select.title = iconOnly ? "" : item.title
        select.alignment = item.tabPinned || centeredGroup ? .center : .left
        if let cell = select.cell as? WorkspaceTabButtonCell {
            cell.showsPanda = pandaBeside
            cell.combinedWindows = iconOnly ? []
                : hidesIcon ? item.combinedWindows.map { (name: $0.name, icon: NSImage?.none) } : item.combinedWindows
            cell.titleLeadingText = iconOnly ? "" : item.titleLeadingText
            if cell.underlaysIcons != underlaysIcon || cell.underlaidIconOpacity != underlaidTabIconOpacity {
                cell.underlaysIcons = underlaysIcon
                cell.underlaidIconOpacity = underlaidTabIconOpacity
                select.needsDisplay = true
            }
        }
        let combinedGroup = groupsTabsByApp && item.iconGroup == .combinedLayouts
        let image = (combinedGroup ? NSImage(systemSymbolName: "square.stack", accessibilityDescription: nil) : nil)
            ?? item.icon ?? (iconOnly ? Self.combinedIcon(item.combinedWindows.compactMap(\.icon)) : nil)
            ?? (iconOnly ? NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil) : nil)
        let icon = image?.copy() as? NSImage
        icon?.size = NSSize(width: 16, height: 16)
        select.image = pandaBeside && hidesIcon ? nil : icon
        // A vertical bar keeps its width, so its icons stay where the titles start.
        select.imagePosition = icon == nil || underlaysIcon || hidesIcon || (pandaBeside && !centeredGroup) ? .noImage
            : item.tabPinned || iconOnly && !tabBarPosition.isVertical ? .imageOnly : .imageLeading
        let appTabs = appTabMembers(for: item.id)
        let accessibilityTitle = appTabs.map {
            combinedGroup ? L("まとめタブ、%d個", $0.count) : L("%@、%d個のウィンドウ", item.title, $0.count)
        } ?? item.title
        select.setAccessibilityLabel(iconOnly ? accessibilityTitle : nil)
        let tabToolTip = appTabs.map { $0.compactMap { $0.toolTip ?? $0.title }.joined(separator: " | ") }
            ?? item.toolTip ?? item.title
        select.setAccessibilityHelp(tabToolTip)
        tab.view.setAccessibilityHelp(tabToolTip)
        select.configureStatus(for: item)
        // Assigning NSButton.title again would switch its cell out of image-only mode.
        tab.close.toolTip = tabCloseTitle
        tab.close.setAccessibilityLabel(tabCloseTitle)
        updateCloseButton(tab)
        let showsPin = item.pinned
        tab.pin.isHidden = !showsPin
        tab.pin.toolTip = L("固定中")
        tab.pin.setAccessibilityLabel(L("固定中"))
        select.showsAudioIndicator = appTabs?.contains { $0.playingAudio && !$0.inCombinedTab } ?? item.playingAudio
        tab.view.configureStatus(for: item)
    }

    /// The icons of a combined tab's windows merged into one tab icon, for tabs that show only icons.
    static func combinedIcon(_ icons: [NSImage]) -> NSImage? {
        guard icons.count > 1 else { return icons.first }
        let shown = Array(icons.prefix(4))
        return NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in
            let frames = shown.count == 2
                ? [NSRect(x: 0, y: 5, width: 11, height: 11), NSRect(x: 5, y: 0, width: 11, height: 11)]
                : shown.indices.map {
                    NSRect(x: CGFloat($0 % 2) * 8, y: CGFloat(1 - $0 / 2) * 8, width: 8, height: 8)
                }
            for (icon, frame) in zip(shown, frames) {
                icon.draw(in: frame)
            }
            return true
        }
    }

    func revealTab(_ view: NSView) {
        layoutSubtreeIfNeeded()
        tabs.window?.contentView?.layoutSubtreeIfNeeded()
        if closeSizing == nil { tabs.scrollToVisible(view.frame) }
        // Submit the highlight before synchronous AX calls can block the next display pass.
        tabs.window?.displayIfNeeded()
        CATransaction.flush()
    }

    func showManagedWindows(_ hasWindows: Bool) {
        hasManagedWindows = hasWindows
        empty.isHidden = hasWindows
        revealsWindow = hasWindows
        stage.layer?.backgroundColor = (hasWindows ? NSColor.clear : NSColor.controlBackgroundColor).cgColor
    }

    /// Shows an attention notice as the tab bar's warning mark, keeping the panes' size. Returns true when a warning
    /// appears or its message changes.
    @discardableResult
    func showNotice(_ message: WorkspaceNotice) -> Bool {
        let warning = message.needsAttention ? message.text : nil
        let changed = noticeMark.message != warning
        if changed {
            noticeMark.message = warning
            updateTabWidths()
            needsLayout = true
        }
        permissionButton.toolTip = L("権限設定\n%@", message.text)
        permissionButton.contentTintColor = message.needsAttention ? .systemOrange : .secondaryLabelColor
        return changed && warning != nil
    }
}
