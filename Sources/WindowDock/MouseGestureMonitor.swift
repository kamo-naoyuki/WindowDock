import AppKit
import WindowDockCore

/// Where a mouse gesture started: a workspace and, for a press over one of its panes, that pane.
struct MouseGestureTarget: Equatable, Sendable {
    var workspace: ObjectIdentifier
    var cell: Int?
    /// Where feedback is shown, in AppKit screen coordinates: the pane, or else the workspace.
    var feedbackFrame: CGRect
}

/// Performs the action bound to a right-button drag over a workspace, like browser mouse gestures.
///
/// Applications receive mouse events before WindowDock could react to them, so an active event tap holds back right
/// presses over a workspace until the gesture is known. A press released without a stroke is replayed as a click, so
/// context menus there open on release; the events of a gesture never reach the window under the pointer. Presses
/// with a modifier key held pass through, so right-dragging still works in applications that use it.
@MainActor
final class MouseGestureMonitor {
    var windowReceivingClick: (NSPoint, Set<CGWindowID>) -> CGWindowID? = WindowAccess.windowReceivingClick
    var isTrusted: () -> Bool = { WindowAccess.isTrusted }
    /// Called when a gesture ends, in place of the right press that it kept from applications.
    var onGesture: (() -> Void)?
    var onFailure: (() -> Void)?
    /// Performs actions that concern every workspace, given the workspace the gesture was made over.
    var performApplicationAction: ((MouseGestureAction, WorkspaceController) -> Void)?

    private let controllers: () -> [WorkspaceController]
    private var tap: MouseGestureTap?
    private var failed = false
    private let feedback = MouseGestureFeedback()

    init(controllers: @escaping () -> [WorkspaceController]) {
        self.controllers = controllers
    }

    var configuration = MouseGestureConfiguration.defaults {
        didSet {
            if configuration.isEnabled != oldValue.isEnabled { refresh() }
        }
    }

    var isEnabled: Bool {
        get { configuration.isEnabled }
        set { configuration.isEnabled = newValue }
    }

    var isRunning: Bool { tap != nil }
    /// The feedback shown while the right button is held, if any.
    var feedbackText: String? { feedback.text }

    /// Starts the event tap while enabled; an active tap needs Accessibility access, so call again when that changes.
    func refresh() {
        guard isEnabled, isTrusted() else {
            stop()
            return
        }
        guard tap == nil, !failed else { return }
        let tap = MouseGestureTap(hooks: MouseGestureTap.Hooks(
            locate: { [weak self] location in MainActor.assumeIsolated { self?.target(at: location) } },
            update: { [weak self] strokes, target in MainActor.assumeIsolated { self?.show(strokes, for: target) } },
            finish: { [weak self] strokes, target in MainActor.assumeIsolated { self?.finish(strokes, for: target) } }
        ))
        guard tap.start() else {
            failed = true
            WindowAccess.logger.error("Could not install the mouse gesture event tap")
            onFailure?()
            return
        }
        self.tap = tap
    }

    func stop() {
        tap?.stop()
        tap = nil
        failed = false
        feedback.hide()
    }

    /// The workspace pane that a right press at `location` (Quartz coordinates, as in events) is over, if any.
    func target(at location: CGPoint) -> MouseGestureTarget? {
        let controllers = controllers()
        guard !controllers.isEmpty, let screenTop = NSScreen.screens.first?.frame.maxY else { return nil }
        let point = NSPoint(x: location.x, y: screenTop - location.y)
        let dropPanels = Set(controllers.flatMap(\.windowDropPanelNumbers).map { CGWindowID($0) })
        guard let windowNumber = windowReceivingClick(point, dropPanels) else { return nil }
        return controllers.lazy.compactMap { $0.mouseGestureTarget(at: point, over: windowNumber) }.first
    }

    static func title(of action: MouseGestureAction) -> String {
        switch action {
        case .previousTab: L("前のタブ")
        case .nextTab: L("次のタブ")
        case .previousUsedTab: L("直前に使ったタブ")
        case .newTab: L("新しいタブ")
        case .previousPane: L("前のペイン")
        case .nextPane: L("次のペイン")
        case .togglePanePin: L("ペインの固定 / 解除")
        case .toggleTabPin: L("タブの固定 / 解除")
        case .splitPaneHorizontally: L("現在のペインを左右に分割")
        case .splitPaneVertically: L("現在のペインを上下に分割")
        case .unsplitPanes: L("分割を解除")
        case .previousWorkspace: L("前のワークスペース")
        case .nextWorkspace: L("次のワークスペース")
        case .findWindow: L("ウィンドウを検索…")
        case .addWindows: L("ウィンドウを追加…")
        case .releaseTab: L("選択中のタブを解除")
        case .maximizeWorkspace: L("最大化 / 復元")
        case .minimizeWorkspace: L("最小化")
        }
    }

    /// The feedback for a gesture while the button is held.
    static func feedback(for gesture: MouseGesture, _ action: MouseGestureAction) -> String {
        gesture.symbol + "  " + title(of: action)
    }

    private func show(_ strokes: [MouseGestureDirection], for target: MouseGestureTarget) {
        guard tap != nil else { return }
        let text = configuration.action(for: strokes).flatMap { action in
            MouseGesture(strokes).map { Self.feedback(for: $0, action) }
        }
        feedback.show(text, centeredIn: target.feedbackFrame)
    }

    /// `strokes` is nil when the gesture was cancelled.
    private func finish(_ strokes: [MouseGestureDirection]?, for target: MouseGestureTarget) {
        feedback.hide()
        guard tap != nil else { return }
        onGesture?()
        guard let action = strokes.flatMap(configuration.action(for:)),
              let controller = controllers().first(where: { ObjectIdentifier($0) == target.workspace })
        else { return }
        if action.isApplicationWide {
            performApplicationAction?(action, controller)
        } else {
            controller.performMouseGesture(action, cell: target.cell)
        }
    }
}

/// The event tap, on a thread of its own so that a busy main thread delays right presses by at most `locateTimeout`
/// instead of stalling mouse input everywhere. Hooks run on the main thread.
private final class MouseGestureTap: @unchecked Sendable {
    struct Hooks {
        var locate: (CGPoint) -> MouseGestureTarget?
        var update: ([MouseGestureDirection], MouseGestureTarget) -> Void
        var finish: ([MouseGestureDirection]?, MouseGestureTarget) -> Void
    }

    private struct Press {
        var down: CGEvent
        var target: MouseGestureTarget
        var recognizer: MouseGestureRecognizer
    }

    private final class Answer: @unchecked Sendable {
        var target: MouseGestureTarget?
    }

    private static let modifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
    private static let locateTimeout: TimeInterval = 0.2

    private let hooks: Hooks
    private let started = DispatchSemaphore(value: 0)
    private var port: CFMachPort?
    private var runLoop: CFRunLoop?
    /// The held press; only the tap thread uses it.
    private var press: Press?

    init(hooks: Hooks) {
        self.hooks = hooks
    }

    /// Returns false if the tap could not be created, e.g. without Accessibility access.
    func start() -> Bool {
        let thread = Thread { [self] in run() }
        thread.name = "WindowDock mouse gestures"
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
        let types: [CGEventType] = [.rightMouseDown, .rightMouseDragged, .rightMouseUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | CGEventMask(1) << $1.rawValue }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { proxy, type, event, info in
                guard let info else { return Unmanaged.passUnretained(event) }
                return Unmanaged<MouseGestureTap>.fromOpaque(info).takeUnretainedValue()
                    .handle(type, event, proxy: proxy)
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
        if let press { Self.onMain { [hooks] in hooks.finish(nil, press.target) } }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent, proxy: CGEventTapProxy) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            // Events may have passed while the tap was off, so the held press may never see its release.
            if let press {
                self.press = nil
                Self.onMain { [hooks] in hooks.finish(nil, press.target) }
            }
            return pass
        case .rightMouseDown:
            if let press {
                self.press = nil
                Self.onMain { [hooks] in hooks.finish(nil, press.target) }
            }
            guard event.flags.isDisjoint(with: Self.modifiers), let target = locate(event.location) else { return pass }
            press = Press(
                down: event.copy() ?? event, target: target, recognizer: MouseGestureRecognizer(start: event.location)
            )
            return nil
        case .rightMouseDragged:
            guard var press else { return pass }
            let strokes = press.recognizer.strokes.count
            press.recognizer.move(to: event.location)
            self.press = press
            if press.recognizer.strokes.count != strokes {
                let strokes = press.recognizer.strokes
                Self.onMain { [hooks] in hooks.update(strokes, press.target) }
            }
            return nil
        case .rightMouseUp:
            guard let press else { return pass }
            self.press = nil
            if press.recognizer.isClick {
                // Posted events enter the system before the one the callback returns, so the click arrives in order.
                press.down.tapPostEvent(proxy)
                return pass
            }
            let strokes = press.recognizer.strokes
            Self.onMain { [hooks] in hooks.finish(strokes, press.target) }
            return nil
        default:
            return pass
        }
    }

    /// Asks the main thread which workspace pane the press is over. A late answer only costs that press its gesture.
    private func locate(_ location: CGPoint) -> MouseGestureTarget? {
        let answer = Answer()
        let answered = DispatchSemaphore(value: 0)
        Self.onMain { [hooks] in
            answer.target = hooks.locate(location)
            answered.signal()
        }
        guard answered.wait(timeout: .now() + Self.locateTimeout) == .success else { return nil }
        return answer.target
    }

    /// Runs `block` on the main run loop, which also runs inside nested event-tracking loops such as menus.
    private static func onMain(_ block: @escaping () -> Void) {
        let main = CFRunLoopGetMain()
        CFRunLoopPerformBlock(main, CFRunLoopMode.commonModes.rawValue, block)
        CFRunLoopWakeUp(main)
    }
}

/// Shows what releasing the right button will do, over the pane the gesture started on.
@MainActor
private final class MouseGestureFeedback {
    private lazy var panel: NSPanel = {
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true
        )
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        let content = NSView()
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.7).cgColor
        content.layer?.cornerRadius = 12
        label.font = .systemFont(ofSize: 22, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: content.centerYAnchor),
        ])
        panel.contentView = content
        return panel
    }()

    private let label = NSTextField(labelWithString: "")
    private(set) var text: String?

    func show(_ text: String?, centeredIn frame: CGRect) {
        guard let text else {
            hide()
            return
        }
        self.text = text
        let panel = panel
        label.stringValue = text
        let size = label.intrinsicContentSize
        let width = ceil(size.width) + 40
        let height = ceil(size.height) + 24
        panel.setFrame(NSRect(x: frame.midX - width / 2, y: frame.midY - height / 2, width: width, height: height),
                       display: true)
        panel.orderFrontRegardless()
    }

    func hide() {
        guard text != nil else { return }
        text = nil
        panel.orderOut(nil)
    }
}
