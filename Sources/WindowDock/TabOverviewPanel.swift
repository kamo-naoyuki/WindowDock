import AppKit
import WindowDockCore

struct TabOverviewItem {
    var number: Int?
    var title: String
    var icon: NSImage?
    var windowID: CGWindowID?
    var onOtherSpace = false
}

/// A key that picks a thumbnail while the overview is shown and Control+Shift is still held.
enum TabOverviewKey: Equatable, Sendable {
    case move(TabOverviewDirection)
    case choose
    case cancel

    init?(keyCode: Int64, flags: CGEventFlags) {
        guard flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
            == [.maskControl, .maskShift]
        else { return nil }
        switch keyCode {
        case 123: self = .move(.left)
        case 124: self = .move(.right)
        case 125: self = .move(.down)
        case 126: self = .move(.up)
        case 36, 76: self = .choose
        case 53: self = .cancel
        default: return nil
        }
    }

    init?(_ event: NSEvent) {
        guard event.type == .keyDown else { return nil }
        self.init(keyCode: Int64(event.keyCode), flags: CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue)))
    }
}

/// Spreads thumbnails of a workspace's other tabs over its panes while Control+Shift is held. Each thumbnail shows
/// the number of its Control+Shift shortcut; clicking one switches to it. The arrow keys pick a thumbnail, which
/// Return or releasing Control+Shift switches to, and Escape closes the overview.
@MainActor
final class TabOverviewPanel {
    private let panel: NSPanel
    private let content = TabOverviewContentView()
    private var loading: Task<Void, Never>?
    private var keyTap: TabOverviewKeyTap?
    private var start = 0
    private var onCancel: (() -> Void)?

    init() {
        panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true
        )
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.contentView = content
    }

    var isVisible: Bool { panel.isVisible }
    var frame: NSRect { panel.frame }
    var itemViews: [TabOverviewItemView] { content.itemViews }
    /// The thumbnail picked with the arrow keys, if any.
    var selectedIndex: Int? { content.selectedIndex }
    /// Whether the overview's keys are kept from the application in front while it is shown.
    var capturesKeys: Bool { keyTap != nil }

    /// `start` is where the current tab would be among `items`; the first arrow key picks a tab next to it.
    func show(
        _ items: [TabOverviewItem], over frame: NSRect, start: Int = 0, thumbnails: WindowThumbnails,
        onSelect: @escaping (Int) -> Void, onCancel: @escaping () -> Void = {}
    ) {
        loading?.cancel()
        self.start = start
        self.onCancel = onCancel
        panel.setFrame(frame, display: false)
        content.setItems(items, onSelect: onSelect)
        panel.orderFrontRegardless()
        startKeyTap()
        let views = content.itemViews
        loading = Task { @MainActor in
            for (view, item) in zip(views, items) {
                guard let id = item.windowID else { continue }
                let image = await thumbnails.image(for: id)
                guard !Task.isCancelled else { return }
                if let image { view.setThumbnail(image) }
            }
        }
    }

    func hide() {
        keyTap?.stop()
        keyTap = nil
        onCancel = nil
        content.selectedIndex = nil
        loading?.cancel()
        loading = nil
        panel.orderOut(nil)
    }

    func close() {
        hide()
        panel.close()
    }

    func handle(_ key: TabOverviewKey) {
        guard panel.isVisible else { return }
        switch key {
        case .move(let direction):
            content.selectedIndex = TabOverviewLayout.index(
                moving: direction, from: content.selectedIndex, frames: content.itemViews.map(\.frame), start: start
            )
        case .choose:
            guard let index = content.selectedIndex, content.itemViews.indices.contains(index) else { return }
            content.itemViews[index].performSelect()
        case .cancel:
            onCancel?()
        }
    }

    private func startKeyTap() {
        guard keyTap == nil, WindowAccess.isTrusted else { return }
        let tap = TabOverviewKeyTap { [weak self] key in MainActor.assumeIsolated { self?.handle(key) } }
        guard tap.start() else {
            WindowAccess.logger.error("Could not install the tab overview key event tap")
            return
        }
        keyTap = tap
    }
}

/// While the overview is shown, an active event tap takes its keys, which would otherwise also reach the application
/// in front, where Control+Shift with an arrow key extends text selections. It runs on a thread of its own so that a
/// busy main thread cannot hold up typing in other applications; keys are handled on the main thread.
private final class TabOverviewKeyTap: @unchecked Sendable {
    private let onKey: (TabOverviewKey) -> Void
    private let started = DispatchSemaphore(value: 0)
    private var port: CFMachPort?
    private var runLoop: CFRunLoop?

    init(onKey: @escaping (TabOverviewKey) -> Void) {
        self.onKey = onKey
    }

    /// Returns false if the tap could not be created, e.g. without Accessibility access.
    func start() -> Bool {
        let thread = Thread { [self] in run() }
        thread.name = "WindowDock tab overview keys"
        thread.qualityOfService = .userInteractive
        thread.start()
        started.wait()
        return runLoop != nil
    }

    func stop() {
        guard let runLoop else { return }
        // A block rather than CFRunLoopStop, which would be lost if the loop has not started running yet.
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { CFRunLoopStop(CFRunLoopGetCurrent()) }
        CFRunLoopWakeUp(runLoop)
    }

    private func run() {
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(1) << CGEventType.keyDown.rawValue,
            callback: { _, type, event, info in
                guard let info else { return Unmanaged.passUnretained(event) }
                return Unmanaged<TabOverviewKeyTap>.fromOpaque(info).takeUnretainedValue().handle(type, event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        )
        else {
            started.signal()
            return
        }
        guard let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            CFMachPortInvalidate(port)
            started.signal()
            return
        }
        let runLoop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(runLoop, source, .commonModes)
        self.port = port
        self.runLoop = runLoop
        started.signal()
        CFRunLoopRun()
        CGEvent.tapEnable(tap: port, enable: false)
        CFRunLoopRemoveSource(runLoop, source, .commonModes)
        CFMachPortInvalidate(port)
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
        case .keyDown:
            guard let key = TabOverviewKey(keyCode: event.getIntegerValueField(.keyboardEventKeycode),
                                           flags: event.flags)
            else { break }
            let main = CFRunLoopGetMain()
            CFRunLoopPerformBlock(main, CFRunLoopMode.commonModes.rawValue) { [onKey] in onKey(key) }
            CFRunLoopWakeUp(main)
            return nil
        default:
            break
        }
        return Unmanaged.passUnretained(event)
    }
}

private final class TabOverviewContentView: NSView {
    private(set) var itemViews: [TabOverviewItemView] = []
    private let selection = NSView()
    var selectedIndex: Int? {
        didSet { if selectedIndex != oldValue { showSelection() } }
    }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        layer?.cornerRadius = 10
        selection.wantsLayer = true
        selection.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.25).cgColor
        selection.layer?.cornerRadius = 14
        selection.isHidden = true
        addSubview(selection)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setItems(_ items: [TabOverviewItem], onSelect: @escaping (Int) -> Void) {
        selectedIndex = nil
        itemViews.forEach { $0.removeFromSuperview() }
        itemViews = items.enumerated().map { index, item in
            let view = TabOverviewItemView(item: item) { onSelect(index) }
            addSubview(view)
            return view
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    override func layout() {
        super.layout()
        let caption: CGFloat = 26
        let frames = TabOverviewLayout.frames(count: itemViews.count, in: bounds.insetBy(dx: 8, dy: 8),
                                              captionHeight: caption)
        for (view, frame) in zip(itemViews, frames) {
            view.frame = NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height + caption)
        }
        showSelection()
    }

    private func showSelection() {
        for (index, view) in itemViews.enumerated() {
            view.isChosen = index == selectedIndex
        }
        guard let selectedIndex, itemViews.indices.contains(selectedIndex) else {
            selection.isHidden = true
            return
        }
        selection.frame = itemViews[selectedIndex].frame.insetBy(dx: -8, dy: -8)
        selection.isHidden = false
    }
}

final class TabOverviewItemView: NSView {
    private let thumbnail = NSImageView()
    private let iconView = NSImageView()
    private let badge = NSTextField(labelWithString: "")
    private let otherSpaceBadge = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let onSelect: () -> Void
    private var hovered = false {
        didSet { updateAppearance() }
    }

    /// Picked with the arrow keys.
    var isChosen = false {
        didSet { if isChosen != oldValue { updateAppearance() } }
    }

    let number: Int?
    var hasThumbnail: Bool { thumbnail.image != nil }

    override var isFlipped: Bool { true }

    init(item: TabOverviewItem, onSelect: @escaping () -> Void) {
        number = item.number
        self.onSelect = onSelect
        super.init(frame: .zero)
        wantsLayer = true
        toolTip = item.title + (item.onOtherSpace ? " · " + L("別のデスクトップにあります") : "")

        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.wantsLayer = true
        thumbnail.layer?.cornerRadius = 8
        thumbnail.layer?.masksToBounds = true
        thumbnail.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        thumbnail.layer?.borderWidth = 3
        addSubview(thumbnail)

        iconView.image = item.icon
        iconView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(iconView)

        titleLabel.stringValue = item.title
        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingMiddle
        addSubview(titleLabel)

        if let number = item.number {
            badge.stringValue = KeyboardShortcutAction.shortcutKey(forTabNumber: number)
            badge.font = .monospacedDigitSystemFont(ofSize: 22, weight: .bold)
            badge.textColor = .white
            badge.alignment = .center
            badge.wantsLayer = true
            badge.drawsBackground = true
            badge.backgroundColor = NSColor.controlAccentColor
            badge.layer?.cornerRadius = 8
            badge.layer?.masksToBounds = true
            addSubview(badge)
        }
        if item.onOtherSpace {
            otherSpaceBadge.image = NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: nil)
            otherSpaceBadge.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            otherSpaceBadge.imageScaling = .scaleProportionallyDown
            otherSpaceBadge.contentTintColor = .white
            otherSpaceBadge.wantsLayer = true
            otherSpaceBadge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
            otherSpaceBadge.layer?.cornerRadius = 8
            otherSpaceBadge.setAccessibilityElement(false)
            addSubview(otherSpaceBadge)
        }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self
        ))
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var badgeFrame: NSRect? { badge.superview == nil ? nil : badge.frame }
    var otherSpaceBadgeFrame: NSRect? { otherSpaceBadge.superview == nil ? nil : otherSpaceBadge.frame }
    var thumbnailFrame: NSRect { thumbnail.frame }

    func setThumbnail(_ image: CGImage) {
        thumbnail.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        layoutIcon()
    }

    override func layout() {
        super.layout()
        let caption: CGFloat = 26
        thumbnail.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - caption))
        titleLabel.frame = NSRect(x: 0, y: thumbnail.frame.maxY + 4, width: bounds.width, height: caption - 6)
        badge.frame = NSRect(x: 8, y: 8, width: 34, height: 30)
        otherSpaceBadge.frame = NSRect(x: thumbnail.frame.maxX - 42, y: 8, width: 34, height: 30)
        layoutIcon()
    }

    private func layoutIcon() {
        let frame = thumbnail.frame
        if hasThumbnail {
            let side = min(40, frame.width / 5)
            iconView.frame = NSRect(x: frame.maxX - side - 8, y: frame.maxY - side - 8, width: side, height: side)
        } else {
            let side = min(96, frame.width / 2, frame.height / 2)
            iconView.frame = NSRect(x: frame.midX - side / 2, y: frame.midY - side / 2, width: side, height: side)
        }
    }

    private func updateAppearance() {
        thumbnail.layer?.borderColor =
            (hovered || isChosen ? NSColor.controlAccentColor : NSColor.white.withAlphaComponent(0.25)).cgColor
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) {}
    // Control-click (Control+Shift is held while the overview is open) arrives as a secondary click.
    override func rightMouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { selectIfInside(event) }
    override func rightMouseUp(with event: NSEvent) { selectIfInside(event) }

    private func selectIfInside(_ event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onSelect()
    }

    func performSelect() { onSelect() }
}
