import AppKit

/// One dismissible title tip, including while another application is active.
@MainActor
final class TabTitleHelp {
    static let shared = TabTitleHelp()

    private weak var owner: NSView?
    private var timer: Timer?
    private let label = NSTextField(wrappingLabelWithString: "")
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)

    private init() {
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isExcludedFromWindowsMenu = true
        panel.collectionBehavior = [.transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        let background = NSView()
        background.wantsLayer = true
        background.layer?.cornerRadius = 5
        background.layer?.backgroundColor = NSColor(white: 0.13, alpha: 0.96).cgColor
        label.font = .toolTipsFont(ofSize: 0)
        label.textColor = .white
        background.addSubview(label)
        panel.contentView = background
    }

    /// Shows `tab`'s accessibility help while the pointer rests on it, after `delay` or the system tooltip delay.
    func begin(for tab: NSView, delay: TimeInterval? = nil) {
        guard owner !== tab else { return }
        stop()
        owner = tab
        let delay = delay ?? (UserDefaults.standard.object(forKey: "NSInitialToolTipDelay") as? Double ?? 500) / 1000
        var showAfter = ProcessInfo.processInfo.systemUptime + delay
        var anchor = NSEvent.mouseLocation
        // A tab may be hidden, covered, or stop receiving mouse events without AppKit delivering mouseExited.
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak tab] _ in
            MainActor.assumeIsolated {
                let point = NSEvent.mouseLocation
                guard let tab, let window = tab.window, window.isVisible, !tab.isHiddenOrHasHiddenAncestor,
                      NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == window.windowNumber,
                      let hit = window.contentView?.superview?.hitTest(window.convertPoint(fromScreen: point)),
                      hit === tab || hit.isDescendant(of: tab) else { return self.stop() }
                guard point == anchor, hit.toolTip == nil, NSEvent.pressedMouseButtons == 0,
                      let title = tab.accessibilityHelp(), !title.isEmpty else {
                    self.hide()
                    anchor = point
                    showAfter = ProcessInfo.processInfo.systemUptime + delay
                    return
                }
                if ProcessInfo.processInfo.systemUptime >= showAfter,
                   !self.panel.isVisible || self.label.stringValue != title {
                    self.show(title, at: point)
                }
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func end(for tab: NSView) {
        if owner === tab { stop() }
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        owner = nil
        hide()
    }

    private func hide() {
        if panel.isVisible { panel.orderOut(nil) }
    }

    private func show(_ title: String, at point: NSPoint) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return }
        let visible = screen.visibleFrame
        label.stringValue = title
        label.preferredMaxLayoutWidth = min(480, visible.width - 16)
        let size = label.fittingSize
        let width = size.width + 12, height = min(visible.height, size.height + 8)
        let x = min(max(point.x, visible.minX), visible.maxX - width)
        let below = point.y - 16 - height
        let y = below >= visible.minY ? below : min(point.y + 16, visible.maxY - height)
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: false)
        label.frame = NSRect(x: 6, y: 4, width: width - 12, height: height - 8)
        panel.orderFrontRegardless()
    }
}
