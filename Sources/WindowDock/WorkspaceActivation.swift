import AppKit
import WindowDockCore

/// Decides which workspace comes forward when WindowDock is activated, and keeps the other workspaces' frames behind it.
@MainActor
final class WorkspaceActivation {
    /// The latest mouse press, in window-server coordinates (top-left origin).
    struct Click {
        var point: CGPoint
        var buttonDown: Bool
        var secondsSinceMouseDown: Double
    }

    private let controllers: () -> [WorkspaceController]
    var latestClick: () -> Click? = WorkspaceActivation.currentClick
    var orderedWindows: () -> [NSWindow] = { NSApp.orderedWindows }

    init(controllers: @escaping () -> [WorkspaceController]) {
        self.controllers = controllers
    }

    /// The workspace whose window is key, falling back to the main or first one.
    var activeController: WorkspaceController? {
        let controllers = controllers()
        return controllers.first { $0.window.isKeyWindow } ?? controllers.first { $0.window.isMainWindow }
            ?? controllers.first
    }

    /// The workspace in front of the others as the user sees it, also while another app is active.
    var frontController: WorkspaceController? {
        let controllers = controllers()
        if let key = controllers.first(where: { $0.window.isKeyWindow }) { return key }
        for window in orderedWindows() where window.isVisible && !window.isMiniaturized {
            if let controller = controllers.first(where: { $0.window === window }) { return controller }
        }
        return activeController
    }

    /// The front workspace on the screen whose menu bar is under `point`, if its tab bar is auto-hidden.
    /// Workspaces behind it on that screen stay hidden so that only one tab bar appears.
    func menuBarRevealTarget(at point: NSPoint, screens: [NSScreen] = NSScreen.screens) -> WorkspaceController? {
        guard let screen = screens.first(where: {
            WindowGeometry.menuBarContains(point, screenFrame: $0.frame, visibleFrame: $0.visibleFrame)
        }) else { return nil }
        let onScreen = controllers().filter {
            !$0.quitting && $0.window.isVisible && $0.window.isOnActiveSpace && !$0.window.isMiniaturized
                && $0.window.screen?.frame == screen.frame
        }
        let front = onScreen.first { $0.window.isKeyWindow }
            ?? orderedWindows().lazy.compactMap { window in onScreen.first { $0.window === window } }.first
        return front?.autoHideTabs == true ? front : nil
    }

    /// Shows the workspace `offset` places from the front one in the Workspace menu's order, skipping minimized ones.
    /// A workspace standing in for another on a different desktop counts as that one.
    @discardableResult
    func cycle(_ offset: Int) -> WorkspaceController? {
        let controllers = controllers().filter { !$0.isSpaceMember }
        let front = frontController.map { $0.spaceGroup.primary ?? $0 }
        let current = front.flatMap { front in controllers.firstIndex { $0 === front } }
        guard let index = WorkspaceCycle.target(from: current, offset: offset, count: controllers.count, isEligible: {
            !controllers[$0].quitting && !controllers[$0].window.isMiniaturized
        }) else { return nil }
        show(controllers[index])
        return controllers[index]
    }

    /// Brings a workspace forward on request, e.g. from the Dock menu or the Workspace menu. On a desktop where
    /// another workspace stands in for it, that one comes forward.
    func show(_ controller: WorkspaceController) {
        bringForward(controller.spaceGroup.workspaceOnActiveDesktop ?? controller)
    }

    /// Selects the tab of `id` and brings forward the workspace whose desktop holds its window.
    func show(_ id: UUID, in controller: WorkspaceController) {
        let target = controller.spaceGroup.workspace(holding: id) ?? controller
        if target.session.focusIfOnOtherSpace(id) { return }
        target.session.select(id)
        bringForward(target)
    }

    private func bringForward(_ controller: WorkspaceController) {
        controller.present()
        // No activation may follow (the app is already active), or the Dock may already have activated the app,
        // raising every workspace and keying the last used one, before its menu item's action arrives.
        sendInactiveWorkspacesBack(behind: controller)
    }

    /// A Dock click brings back only the last used workspace.
    func reopen() {
        activeController?.present()
        sendInactiveWorkspacesBack()
    }

    func applicationDidBecomeActive() {
        // The auto-hidden tab bar is a non-activating panel, so its click activates WindowDock explicitly.
        // Like a click on the workspace itself, it leaves the other workspaces where they are.
        if let clicked = controllers().first(where: { $0.claimToolbarActivation() }) {
            clicked.window.makeKey()
            return
        }
        // A click raises only the clicked workspace, which is not key yet; guessing the active workspace now
        // would send the clicked one behind the others until the mouse is released.
        if let (clicked, point) = activatingClick() {
            if let controller = controllers().first(where: { CGWindowID($0.window.windowNumber) == clicked }) {
                // Like a titlebar click, the click returns focus to the selected window once released.
                controller.scheduleSelectedWindowRaise(activate: !controller.handlesActivatingClick(at: point))
            }
            return
        }
        activeController?.scheduleSelectedWindowRaise()
        sendInactiveWorkspacesBack()
    }

    private func activatingClick() -> (window: CGWindowID, point: CGPoint)? {
        guard let click = latestClick(), let windows = try? WindowAccess.windowServerWindows() else { return nil }
        return WindowHitTesting.activatingClick(
            at: click.point,
            windows: windows.map { ($0.id, $0.processID, $0.frame) },
            ownPID: ProcessInfo.processInfo.processIdentifier,
            buttonDown: click.buttonDown, secondsSinceMouseDown: click.secondsSinceMouseDown
        ).map { ($0, click.point) }
    }

    private static func currentClick() -> Click? {
        guard let screen = NSScreen.screens.first else { return nil }
        let point = NSEvent.mouseLocation
        let age =
            [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown].map {
                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
            }.min() ?? .infinity
        return Click(
            point: CGPoint(x: point.x, y: screen.frame.maxY - point.y),
            buttonDown: NSEvent.pressedMouseButtons != 0, secondsSinceMouseDown: age
        )
    }

    /// Activating the app raises every workspace's backdrop; keep the other workspaces behind so their frames don't cover the active one.
    private func sendInactiveWorkspacesBack(behind active: WorkspaceController? = nil) {
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let active = active ?? self.activeController else { return }
                // The workspaces sharing the active one's tabs are on other desktops.
                for controller in self.controllers()
                    where !active.spaceGroup.contains(controller) && controller.window.isVisible
                    && !controller.window.isMiniaturized {
                    controller.window.orderBack(nil)
                }
            }
        }
    }
}
