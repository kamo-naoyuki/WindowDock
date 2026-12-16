import AppKit
import WindowDockCore

/// A window chooser shared by the app icon and the popover under the pointer. Each window's tab shows its whole
/// name, and the tabs wrap onto more rows when they don't fit across the screen.
@MainActor
final class ApplicationTabChooser: NSObject, NSPopoverDelegate {
    private final class Document: NSView {
        override var isFlipped: Bool { true }
    }

    private static let inset: CGFloat = 8
    private static let rowHeight: CGFloat = 30
    private static let footerHeight: CGFloat = 30

    let anchorID: UUID
    private weak var anchor: NSView?
    private let popover = NSPopover()
    private let content = Document()
    private var limit = NSSize.zero
    private var pages: [ApplicationTabLayout.Page] = []
    private var pageIndex = 0
    private var pageButtons: [NSButton] = []
    private let onSelect: (UUID) -> Void
    private let onRemove: (UUID) -> Void
    private let onHover: (UUID, Bool) -> Void
    private let makeContextMenu: (UUID) -> NSMenu
    private let configureDrag: (WorkspaceTabButton, UUID) -> Void
    private let onScrollWheel: (NSEvent, UUID) -> Bool
    private let pointerLocation: () -> NSPoint
    var isMenuTracking = false {
        didSet { exitTime = nil }
    }
    private(set) var hoveredID: UUID?
    private var displayed: [WorkspaceTabItem] = []
    private var choices: [ApplicationTabChoice] = []
    private var closeTitle = ""
    private var iconUnderlay: CGFloat?
    var closeOnActiveTab: Bool {
        didSet { updateAppearance() }
    }
    private var exitTime: TimeInterval?
    private var timer: Timer?

    var isShown: Bool { popover.isShown }
    var screenFrame: NSRect? { isShown ? content.window?.frame : nil }

    /// `configureDrag` lets each available window's tab be dragged out of the chooser like a tab of the tab bar.
    init(anchorID: UUID, anchor: NSView, items: [WorkspaceTabItem], closeTitle: String, closeOnActiveTab: Bool,
         iconUnderlay: CGFloat?, onHover: @escaping (UUID, Bool) -> Void, onSelect: @escaping (UUID) -> Void,
         onRemove: @escaping (UUID) -> Void, makeContextMenu: @escaping (UUID) -> NSMenu,
         configureDrag: @escaping (WorkspaceTabButton, UUID) -> Void,
         onScrollWheel: @escaping (NSEvent, UUID) -> Bool, pointerLocation: @escaping () -> NSPoint) {
        self.anchorID = anchorID
        self.anchor = anchor
        self.onSelect = onSelect
        self.onRemove = onRemove
        self.onHover = onHover
        self.makeContextMenu = makeContextMenu
        self.configureDrag = configureDrag
        self.onScrollWheel = onScrollWheel
        self.pointerLocation = pointerLocation
        self.closeOnActiveTab = closeOnActiveTab
        super.init()
        let controller = NSViewController()
        controller.view = content
        popover.contentViewController = controller
        // The icon must receive its first click, not spend it dismissing a transient popover.
        popover.behavior = .applicationDefined
        popover.animates = false
        popover.delegate = self
        update(items, closeTitle: closeTitle, iconUnderlay: iconUnderlay)
        popover.show(relativeTo: anchor.bounds.intersection(anchor.visibleRect), of: anchor, preferredEdge: .maxY)
        // The popover's window stays just above the tab bar's window. A tab bar that is always shown lies in the
        // workspace's own window, which the panes' windows of other applications come in front of.
        if let window = content.window, window.level.rawValue < NSWindow.Level.floating.rawValue {
            window.level = .floating
        }

        // The arrow and window margins need not send tracking-area entries, and exiting the anchor and
        // entering the popover arrive from different windows, not necessarily in that order.
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.isShown else { return timer.invalidate() }
                self.updateHover(at: self.pointerLocation(), now: ProcessInfo.processInfo.systemUptime)
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func update(_ items: [WorkspaceTabItem], closeTitle: String, iconUnderlay: CGFloat?) {
        guard let anchor, let window = anchor.window else { return }
        let frame = window.convertToScreen(anchor.convert(anchor.bounds.intersection(anchor.visibleRect), to: nil))
        let pointer = pointerLocation()
        let point = frame.contains(pointer) ? pointer : NSPoint(x: frame.midX, y: frame.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? window.screen else { return }
        // Leave room for the native popover's border, arrow and shadow.
        let visible = screen.visibleFrame
        let limit = NSSize(width: visible.width - 32, height: visible.height - 40)
        guard limit != self.limit || self.closeTitle != closeTitle || self.iconUnderlay != iconUnderlay
            || !items.elementsEqual(displayed, by: Self.looksSame)
        else { return }
        let firstIndex = pages.indices.contains(pageIndex) ? pages[pageIndex].indices.lowerBound : 0
        let visibleID = hoveredID ?? (displayed.indices.contains(firstIndex) ? displayed[firstIndex].id : anchorID)
        displayed = items
        self.limit = limit
        self.closeTitle = closeTitle
        self.iconUnderlay = iconUnderlay
        choices = items.map {
            ApplicationTabChoice($0, chooser: self, closeTitle: closeTitle,
                                 opensFromIcon: items.count > 1 && $0.id == anchorID)
        }
        let sizes = choices.map { $0.size(maxWidth: limit.width - 2 * Self.inset) }
        pages = ApplicationTabLayout.pages(sizes: sizes, limit: limit)
        if pages.count > 1 {
            pages = ApplicationTabLayout.pages(
                sizes: sizes, limit: NSSize(width: limit.width, height: limit.height - Self.footerHeight)
            )
        }
        let index = items.firstIndex(where: { $0.id == visibleID }) ?? min(firstIndex, max(0, items.count - 1))
        pageIndex = pages.firstIndex(where: { $0.indices.contains(index) }) ?? 0
        showPage()
    }

    private func showPage() {
        content.subviews.forEach { $0.removeFromSuperview() }
        pageButtons = []
        guard pages.indices.contains(pageIndex) else { return close() }
        let page = pages[pageIndex]
        if let hoveredID, !page.indices.contains(where: { choices[$0].id == hoveredID }) {
            setHovered(nil)
        }
        var footer: NSStackView?
        if pages.count > 1 {
            let previous = NSButton(title: "‹", target: self, action: #selector(changePage(_:)))
            previous.tag = -1
            previous.isEnabled = pageIndex > 0
            previous.setAccessibilityLabel(L("前のページ"))
            let next = NSButton(title: "›", target: self, action: #selector(changePage(_:)))
            next.tag = 1
            next.isEnabled = pageIndex + 1 < pages.count
            next.setAccessibilityLabel(L("次のページ"))
            pageButtons = [previous, next]
            let label = NSTextField(labelWithString: "\(pageIndex + 1) / \(pages.count)")
            label.alignment = .center
            footer = NSStackView(views: [previous, label, next])
            footer?.spacing = 12
        }
        let footerWidth = ceil(footer?.fittingSize.width ?? 0)
        let footerHeight = ceil(footer?.fittingSize.height ?? 0)
        let width = max(page.size.width, footerWidth + 2 * Self.inset)
        let height = page.size.height + footerHeight
        popover.contentSize = NSSize(width: width, height: height)
        content.frame.size = popover.contentSize
        for (index, frame) in zip(page.indices, page.frames) {
            choices[index].view.frame = frame.offsetBy(dx: (width - page.size.width) / 2, dy: 0)
            content.addSubview(choices[index].view)
        }
        if let footer {
            footer.frame = NSRect(x: (width - footerWidth) / 2, y: page.size.height,
                                  width: footerWidth, height: footerHeight)
            content.addSubview(footer)
        }
        updateAppearance()
    }

    @objc private func changePage(_ sender: NSButton) {
        let next = pageIndex + sender.tag
        guard pages.indices.contains(next) else { return }
        let previousFrame = sender.window?.convertToScreen(sender.convert(sender.bounds, to: nil))
        setHovered(nil)
        exitTime = nil
        pageIndex = next
        showPage()
        // A shorter page must not move its controls away from the pointer and immediately dismiss itself.
        guard let previousFrame, let window = content.window,
              let button = pageButtons.first(where: { $0.tag == sender.tag }),
              let screen = NSScreen.screens.first(where: {
                  $0.frame.contains(NSPoint(x: previousFrame.midX, y: previousFrame.midY))
              }) else { return }
        content.layoutSubtreeIfNeeded()
        let currentFrame = window.convertToScreen(button.convert(button.bounds, to: nil))
        let proposed = window.frame.offsetBy(dx: previousFrame.midX - currentFrame.midX,
                                             dy: previousFrame.midY - currentFrame.midY)
        if let fitted = WindowGeometry.restoredFrame(proposed, visibleFrames: [screen.visibleFrame],
                                                     minimumSize: .zero) {
            window.setFrameOrigin(fitted.origin)
        }
    }

    private static func looksSame(_ lhs: WorkspaceTabItem, _ rhs: WorkspaceTabItem) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.toolTip == rhs.toolTip && lhs.selected == rhs.selected
            && lhs.icon == rhs.icon && lhs.playingAudio == rhs.playingAudio && lhs.onOtherSpace == rhs.onOtherSpace
            && lhs.shortcutNumber == rhs.shortcutNumber && lhs.pinned == rhs.pinned && lhs.displayed == rhs.displayed
            && lhs.tabSwitchTarget == rhs.tabSwitchTarget && lhs.paneGroup == rhs.paneGroup
            && lhs.inCombinedTab == rhs.inCombinedTab
            && lhs.combinedWindows.elementsEqual(rhs.combinedWindows, by: { $0.name == $1.name && $0.icon == $1.icon })
    }

    /// The available window under the pointer; windows of combined tabs are listed but can't be hovered or chosen.
    func choiceID(at point: NSPoint) -> UUID? {
        guard isShown, let window = content.window else { return nil }
        let local = window.convertPoint(fromScreen: point)
        return choices.first {
            let view = $0.view
            return $0.available && view.window === window
                && view.bounds.intersection(view.visibleRect).contains(view.convert(local, from: nil))
        }?.id
    }

    private func updateAppearance() {
        for choice in choices { choice.update(hovered: choice.id == hoveredID, closeOnActiveTab: closeOnActiveTab) }
    }

    private func setHovered(_ id: UUID?) {
        guard id != hoveredID else { return }
        let previous = hoveredID
        hoveredID = id
        updateAppearance()
        if let previous { onHover(previous, false) }
        if let id { onHover(id, true) }
    }

    private func updateHover(at point: NSPoint, now: TimeInterval) {
        guard let anchor, !anchor.isHiddenOrHasHiddenAncestor, let window = anchor.window, window.isVisible else {
            close()
            return
        }
        guard !isMenuTracking else { return }
        setHovered(choiceID(at: point))
        updateAppearance()
        let anchorPoint = anchor.convert(window.convertPoint(fromScreen: point), from: nil)
        if screenFrame?.contains(point) == true
            || anchor.bounds.intersection(anchor.visibleRect).contains(anchorPoint) {
            exitTime = nil
        } else if let exitTime {
            if now - exitTime >= 0.16 { close() }
        } else {
            exitTime = now
        }
    }

    @objc private func selectWindow(_ sender: NSButton) {
        guard let id = sender.cell?.representedObject as? UUID else { return }
        close()
        onSelect(id)
    }

    @objc private func removeWindow(_ sender: NSButton) {
        guard let id = sender.cell?.representedObject as? UUID else { return }
        onRemove(id)
    }

    func popoverDidClose(_ notification: Notification) {
        setHovered(nil)
        timer?.invalidate()
        timer = nil
    }

    func close() {
        setHovered(nil)
        timer?.invalidate()
        timer = nil
        if isShown { popover.performClose(nil) }
    }

    @MainActor
    private final class ApplicationTabChoice {
        /// A choice grows with its name up to this width, then wraps it onto at most `maximumTitleLines` lines and
        /// ends it with an ellipsis; its tooltip keeps the whole name.
        static let maximumWidth: CGFloat = 360
        static let maximumTitleLines = 3

        let id: UUID
        let selected: Bool
        /// False for a window of a combined tab: it is shown dimmed and opens only with its combined tab.
        let available: Bool
        let view: WorkspaceTabGroup
        private let select: WorkspaceTabButton
        private let close = WorkspaceChromeView.makeTabCloseButton()

        private var preferredWidth: CGFloat {
            min(Self.maximumWidth, max(116, select.intrinsicContentSize.width + select.preferredIndicatorInset + 34))
        }

        /// `opensFromIcon` marks the window that clicking the app's icon brings forward: the chooser's anchor is the
        /// app's visible tab, which stands for its selected, shown or most recently used window.
        init(_ item: WorkspaceTabItem, chooser: ApplicationTabChooser, closeTitle: String, opensFromIcon: Bool) {
            id = item.id
            selected = item.selected
            available = !item.inCombinedTab
            select = WorkspaceTabButton(title: item.title, target: chooser, action: #selector(chooser.selectWindow(_:)))
            select.cell?.representedObject = item.id
            select.isEnabled = available
            select.isBordered = false
            select.lineBreakMode = .byWordWrapping
            select.cell?.wraps = true
            select.cell?.usesSingleLineMode = false
            let help = (item.toolTip ?? item.title) + (opensFromIcon ? " · " + L("アイコンのクリックで開きます") : "")
            select.toolTip = help
            select.setAccessibilityHelp(help)
            select.configureStatus(for: item)
            if opensFromIcon {
                select.setAccessibilityValue(
                    [select.accessibilityValue() as? String, L("アイコンのクリックで開きます")]
                        .compactMap { $0 }.joined(separator: " · ")
                )
            }
            let image = item.icon ?? WorkspaceChromeView.combinedIcon(item.combinedWindows.compactMap(\.icon))
            if let icon = image?.copy() as? NSImage {
                icon.size = NSSize(width: 16, height: 16)
                select.image = icon
                if let opacity = chooser.iconUnderlay, let cell = select.cell as? WorkspaceTabButtonCell {
                    cell.underlaysIcons = true
                    cell.underlaidIconOpacity = opacity
                    select.imagePosition = .noImage
                    select.alignment = .left
                } else {
                    select.imagePosition = .imageLeading
                }
            }
            view = WorkspaceTabGroup(views: [select, close])
            view.orientation = .horizontal
            view.alignment = .centerY
            view.distribution = .fill
            view.spacing = 2
            view.edgeInsets = NSEdgeInsets(top: 0, left: 7, bottom: 0, right: 7)
            view.wantsLayer = true
            view.layer?.cornerRadius = 6
            view.showsTitleHelp = false
            view.configureStatus(for: item)
            select.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            select.setContentHuggingPriority(.defaultLow, for: .horizontal)
            select.heightAnchor.constraint(equalTo: view.heightAnchor).isActive = true
            view.onScrollWheel = { [weak chooser] event in chooser?.onScrollWheel(event, item.id) == true }
            if available {
                select.makeContextMenu = { [weak chooser] in
                    guard let chooser else { return NSMenu() }
                    chooser.setHovered(nil)
                    return chooser.makeContextMenu(item.id)
                }
                view.onSpringLoad = { [weak chooser] in
                    chooser?.close()
                    chooser?.onSelect(item.id)
                }
                chooser.configureDrag(select, item.id)
            } else {
                view.highlightsOnHover = false
                view.alphaValue = 0.45
            }
            close.target = chooser
            close.action = #selector(chooser.removeWindow(_:))
            close.cell?.representedObject = item.id
            close.toolTip = closeTitle
            close.setAccessibilityLabel(closeTitle)
            let pin = WorkspaceChromeView.makeTabPinImage()
            pin.isHidden = !item.pinned
            view.addSubview(pin, positioned: .above, relativeTo: nil)
            NSLayoutConstraint.activate([
                pin.trailingAnchor.constraint(equalTo: select.trailingAnchor),
                pin.topAnchor.constraint(equalTo: view.topAnchor, constant: 3),
            ])
            if opensFromIcon {
                let marker = IconTargetMarker()
                marker.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(marker, positioned: .above, relativeTo: nil)
                NSLayoutConstraint.activate([
                    marker.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 2),
                    marker.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                    marker.widthAnchor.constraint(equalToConstant: 3),
                    marker.heightAnchor.constraint(equalTo: view.heightAnchor, constant: -14),
                ])
            }
        }

        func size(maxWidth: CGFloat) -> NSSize {
            let width = min(preferredWidth, maxWidth)
            let bounds = NSRect(x: 0, y: 0, width: width - 34 - select.preferredIndicatorInset,
                                height: ApplicationTabChooser.rowHeight)
            let titleWidth = select.cell!.titleRect(forBounds: bounds).width
            // A symbol image can make NSButtonCell.cellSize ignore the wrapped title's height.
            let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
            let fitting = NSSize(width: titleWidth, height: .greatestFiniteMagnitude)
            let text = select.attributedTitle.boundingRect(with: fitting, options: options)
            let lines = NSAttributedString(
                string: Array(repeating: "A", count: Self.maximumTitleLines).joined(separator: "\n"),
                attributes: [.font: select.font ?? .systemFont(ofSize: 12)]
            ).boundingRect(with: fitting, options: options)
            return NSSize(width: width,
                          height: max(ApplicationTabChooser.rowHeight, ceil(min(text.height, lines.height)) + 8))
        }

        func update(hovered: Bool, closeOnActiveTab: Bool) {
            view.setHoveredAppearance(hovered)
            close.isHidden = !available || !(closeOnActiveTab ? selected : hovered)
        }
    }

    /// The accent bar at the leading edge of the window that clicking the app's icon brings forward.
    final class IconTargetMarker: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: bounds.width / 2, yRadius: bounds.width / 2).fill()
        }
    }
}
