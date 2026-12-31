import AppKit
import WindowDockCore

/// A grid selector whose right-click menu changes the split's ratio instead of its number of panes.
final class GridSelectorButton: NSPopUpButton {
    var makeRatioMenu: (() -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? { makeRatioMenu?() }

    // A pop-up button would otherwise open its own menu for a right-click too.
    override func rightMouseDown(with event: NSEvent) {
        guard let menu = menu(for: event) else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}

/// Opens a divider's menu for right-clicks that reach the pane windows beside it instead of the workspace.
///
/// macOS gives a resizable window the clicks just outside its frame, for resizing it, so windows in front of the
/// workspace take those on a narrow divider. Global monitors still see them. The menu opens on release, as the other
/// application is still handling the press before that.
@MainActor
final class PaneDividerRightClick {
    var windowReceivingClick: (NSPoint, Set<CGWindowID>) -> CGWindowID? = WindowAccess.windowReceivingClick
    var openMenu: (NSMenu, NSPoint) -> Void = { $0.popUp(positioning: nil, at: $1, in: nil) }
    private static let clickDistance: CGFloat = 4
    private var press: (controller: WorkspaceController, point: NSPoint)?

    /// `point` is in AppKit screen coordinates, for a press that reached another application.
    func begin(at point: NSPoint, controllers: [WorkspaceController]) {
        press = nil
        let candidates = controllers.filter { $0.paneDividerMenu(at: point) != nil }
        guard !candidates.isEmpty else { return }
        let dropPanels = Set(controllers.flatMap(\.windowDropPanelNumbers).map { CGWindowID($0) })
        // Another window covering the divider keeps its click.
        guard let window = windowReceivingClick(point, dropPanels),
              let controller = candidates.first(where: { $0.mouseGestureTarget(at: point, over: window) != nil })
        else { return }
        press = (controller, point)
    }

    func end(at point: NSPoint) {
        guard let press else { return }
        self.press = nil
        guard hypot(point.x - press.point.x, point.y - press.point.y) <= Self.clickDistance,
              let menu = press.controller.paneDividerMenu(at: press.point)
        else { return }
        openMenu(menu, point)
    }
}

/// Shows the ratio beside the pointer while a divider is dragged, in front of the panes' windows.
final class PaneRatioLabel: NSPanel {
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .floating
        collectionBehavior = [.transient, .ignoresCycle]
        animationBehavior = .none

        let background = NSView()
        background.wantsLayer = true
        background.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.75).cgColor
        background.layer?.cornerRadius = 6
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        background.addSubview(label)
        contentView = background
    }

    required init?(coder: NSCoder) { nil }

    func show(_ text: String, near point: NSPoint) {
        label.stringValue = text
        label.sizeToFit()
        let size = NSSize(width: ceil(label.frame.width) + 16, height: ceil(label.frame.height) + 8)
        label.setFrameOrigin(NSPoint(x: 8, y: 4))
        setFrame(NSRect(origin: NSPoint(x: point.x + 14, y: point.y + 14), size: size), display: true)
        orderFrontRegardless()
    }
}

@MainActor
enum PaneRatioPrompt {
    /// Asks for a ratio with a share for each of the panes; nil when canceled.
    static func run(current lengths: [CGFloat]) -> [CGFloat]? {
        let alert = NSAlert()
        alert.messageText = L("ペインの比率")
        let example = lengths.count == 2 ? "60:40" : lengths.count == 3 ? "50:30:20" : "40:20:20:20"
        let help = L("%d個の数字を「:」で区切って入力してください（例: %@）。どのペインも全体の5%%以上にしてください。", lengths.count, example)
        alert.informativeText = help
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = PaneRatio.percentages(lengths).map(String.init).joined(separator: ":")
        field.setAccessibilityLabel(alert.messageText)
        alert.accessoryView = field
        alert.addButton(withTitle: L("変更"))
        alert.addButton(withTitle: L("キャンセル"))
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        while alert.runModal() == .alertFirstButtonReturn {
            if let ratio = PaneRatio.parse(field.stringValue, count: lengths.count) { return ratio }
            alert.informativeText = L("この比率は使えません。") + "\n" + help
            field.selectText(nil)
        }
        return nil
    }
}
