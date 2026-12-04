import AppKit
import WindowDockCore

/// Carries a shown window of a helper process to the next desktop while it is dragged in follow mode, with
/// Control-Right Arrow or by holding it at the screen's right edge (also after a tab click), releasing it after the
/// switch or during it, then comes back each time. Uses the real pointer and switches desktops for real, so it runs
/// only in its own harness process (`--space-transfer-only`) and needs a second desktop to the right of the current one.
@MainActor
enum SpaceTransferSmoke {
    private typealias Connection = @convention(c) () -> Int32
    private typealias CopyDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias MoveWindowsToSpace = @convention(c) (Int32, CFArray, UInt64) -> Void

    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

    private static var connection: Int32? {
        dlsym(skyLight, "SLSMainConnectionID").map { unsafeBitCast($0, to: Connection.self)() }
    }

    /// The current Space of the main display and all of its Spaces, in order.
    private static func mainDisplaySpaces() -> (current: UInt64, spaces: [[String: Any]])? {
        guard let connection, let copy = dlsym(skyLight, "SLSCopyManagedDisplaySpaces"),
              let displays = unsafeBitCast(copy, to: CopyDisplaySpaces.self)(connection)?
                  .takeRetainedValue() as? [[String: Any]],
              let display = displays.first,
              let currentSpace = display["Current Space"] as? [String: Any],
              let current = (currentSpace["ManagedSpaceID"] as? NSNumber)?.uint64Value,
              let spaces = display["Spaces"] as? [[String: Any]]
        else { return nil }
        return (current, spaces)
    }

    /// The current desktop of the main display and the desktops after it.
    private static func desktopsFromCurrent() -> (current: UInt64, following: [UInt64])? {
        guard let (current, spaces) = mainDisplaySpaces() else { return nil }
        let ids = spaces.compactMap { ($0["ManagedSpaceID"] as? NSNumber)?.uint64Value }
        guard let index = ids.firstIndex(of: current) else { return nil }
        return (current, Array(ids[(index + 1)...]))
    }

    /// A desktop (not a full-screen Space) of the main display other than the shown one, or nil without one.
    static func desktopNotShown() -> UInt64? {
        guard let (current, spaces) = mainDisplaySpaces() else { return nil }
        return spaces.lazy.filter { ($0["type"] as? NSNumber)?.intValue == 0 }
            .compactMap { ($0["ManagedSpaceID"] as? NSNumber)?.uint64Value }.first { $0 != current }
    }

    /// Moves a window of this process to `space` without showing it; SkyLight lets an app move only its own windows.
    static func move(_ window: NSWindow, toSpace space: UInt64) {
        guard let connection, let move = dlsym(skyLight, "SLSMoveWindowsToManagedSpace") else { return }
        unsafeBitCast(move, to: MoveWindowsToSpace.self)(
            connection, [NSNumber(value: window.windowNumber)] as CFArray, space
        )
    }

    private static func shownSpaces() -> Set<UInt64> {
        (try? WindowAccess.spaceSnapshot(for: []).shown) ?? []
    }

    private static func spaces(of id: CGWindowID) -> Set<UInt64> {
        (try? WindowAccess.spaceSnapshot(for: [id]).windows[id]) ?? []
    }

    private static let hidSource = CGEventSource(stateID: .hidSystemState)

    private static func postMouse(_ type: CGEventType, _ point: CGPoint) {
        let event = CGEvent(
            mouseEventSource: hidSource,
            mouseType: type,
            mouseCursorPosition: point,
            mouseButton: .left
        )
        event?.flags = []
        event?.post(tap: .cghidEventTap)
    }

    /// Presses Control with an arrow key, like the Mission Control shortcut for the adjacent desktop.
    private static func switchDesktop(right: Bool) {
        func control(_ down: Bool) {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 59, keyDown: down)
            event?.type = .flagsChanged
            event?.flags = down ? .maskControl : []
            event?.post(tap: .cghidEventTap)
            usleep(40000)
        }
        control(true)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: right ? 124 : 123, keyDown: down)
            event?.flags = [.maskControl, .maskSecondaryFn, .maskNumericPad]
            event?.post(tap: .cghidEventTap)
            usleep(40000)
        }
        control(false)
    }

    static func run() -> [String] {
        let held = carry(releasingAfter: 60).map { "held after the switch: \($0)" }
        let released = carry(releasingAfter: 2).map { "released during the switch: \($0)" }
        let edge = carry(releasingAfter: 20, overScreenEdge: true).map { "held at the screen edge: \($0)" }
        let client = carry(releasingAfter: 20, overScreenEdge: true, clientDrag: true)
            .map { "dragged by the app to the screen edge: \($0)" }
        let afterTabClick = carry(releasingAfter: 20, overScreenEdge: true, clickingTab: true)
            .map { "held at the screen edge after a tab click: \($0)" }
        return held + released + edge + client + afterTabClick
    }

    /// Releases the dragged window `ticks` drag events (about 45 ms each) after the desktop switch, which comes from
    /// the desktop shortcut or, with `overScreenEdge`, from holding the window at the screen's right edge. With
    /// `clientDrag`, the helper drags the window itself from its content, like Chrome and Electron apps. With
    /// `clickingTab`, a tab is clicked first, after which AppKit would report moving the workspace to Dock as a drag.
    private static func carry(
        releasingAfter ticks: Int, overScreenEdge: Bool = false, clientDrag: Bool = false, clickingTab: Bool = false
    ) -> [String] {
        fputs(
            "-- releasing \(ticks) drag events after the switch\(overScreenEdge ? " at the screen edge" : "")"
                + "\(clientDrag ? ", dragged by the app" : "")\(clickingTab ? ", after a tab click" : "")\n", stderr
        )
        guard WindowAccess.isTrusted else { return ["the Space transfer check needs Accessibility permission"] }
        guard let desktops = desktopsFromCurrent(), let next = desktops.following.first else {
            return ["the Space transfer check needs another desktop to the right of the current one"]
        }
        let home = desktops.current
        let helper: WindowSessionSmoke.ActivationHelperProcess
        switch WindowSessionSmoke.ActivationHelperProcess.launch(resizable: true, clientDrag: clientDrag) {
        case .success(let launched): helper = launched
        case .failure(let failure): return [failure.message]
        }
        var returnedHome = false
        defer {
            if !returnedHome, shownSpaces().contains(next) {
                switchDesktop(right: false)
                RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            }
            helper.terminate()
        }
        func element(_ index: Int) -> AXUIElement? {
            guard let application = NSRunningApplication(processIdentifier: helper.pid) else { return nil }
            return WindowAccess.windowElements(application)?.first {
                WindowAccess.windowID(of: $0) == CGWindowID(helper.windows[index])
            }
        }
        var elements = [element(0), element(1)]
        let lookupDeadline = Date().addingTimeInterval(3)
        while elements.contains(where: { $0 == nil }), Date() < lookupDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            elements = [element(0), element(1)]
        }
        guard let leader = elements[0], let peer = elements[1],
              let application = NSRunningApplication(processIdentifier: helper.pid)
        else { return ["could not find the Space transfer helper windows"] }
        let leaderID = CGWindowID(helper.windows[0])

        let controller = WorkspaceController(name: "Space transfer")
        let workspaceWindow = controller.window
        controller.managedWindowMoveAction = .follow
        defer {
            controller.quitting = true
            workspaceWindow.orderOut(nil)
        }
        let followInput = ManagedWindowFollowInput()
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        var buttonDown = false
        var lastPoll = Date.distantPast
        let began = Date()
        var lastLine = ""
        var phase = "setup"
        func log() {
            let workspaceID = CGWindowID(workspaceWindow.windowNumber)
            let peerFrame = (try? WindowAccess.frame(peer)).map { "(\(Int($0.minX)),\(Int($0.minY)))" } ?? "?"
            let leaderFrame = (try? WindowAccess.frame(leader)).map { "(\(Int($0.minX)),\(Int($0.minY)))" } ?? "?"
            let elsewhere = controller.session.windowsOnOtherSpaces.count
            let line = "\(phase) tracking=\(controller.isTrackingManagedWindowDrag) elsewhere=\(elsewhere) "
                + "leaderSpaces=\(spaces(of: leaderID).sorted()) workspaceSpaces=\(spaces(of: workspaceID).sorted()) "
                + "shown=\(shownSpaces().sorted()) workspace=(\(Int(workspaceWindow.frame.minX)),"
                + "\(Int(workspaceWindow.frame.minY))) leader=\(leaderFrame) peer=\(peerFrame)"
            if line != lastLine {
                fputs(String(format: "%6.2f ", Date().timeIntervalSince(began)) + line + "\n", stderr)
                lastLine = line
            }
        }
        // Stands in for App.swift's 50 ms WindowServer poll while the button is down.
        func pump(_ seconds: TimeInterval, until condition: () -> Bool = { false }) {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition(), Date() < deadline {
                if let event = NSApp.nextEvent(
                    matching: .any, until: Date().addingTimeInterval(0.01), inMode: .default, dequeue: true
                ) {
                    NSApp.sendEvent(event)
                }
                if Date().timeIntervalSince(lastPoll) >= 0.05 {
                    lastPoll = Date()
                    if buttonDown, controller.isTrackingManagedWindowDrag,
                       let windows = try? WindowAccess.windowServerWindows() {
                        followInput.update(using: windows, controllers: [controller])
                    }
                    log()
                }
            }
            log()
        }
        // Stands in for App.swift's global mouse monitor.
        func drag(to point: CGPoint) {
            postMouse(.leftMouseDragged, point)
            pump(0.005)
            followInput.updateLatestFrames(controllers: [controller])
        }

        workspaceWindow.setFrame(NSRect(x: 160, y: 140, width: 1000, height: 620), display: true)
        workspaceWindow.orderFrontRegardless()
        controller.session.add([
            WindowCandidate(element: leader, application: application, title: "Space leader"),
            WindowCandidate(element: peer, application: application, title: "Space peer"),
        ])
        controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        pump(1)
        helper.send("raise 1")
        helper.send("raise 0")
        pump(0.5)
        guard let leaderStart = try? WindowAccess.frame(leader), let peerStart = try? WindowAccess.frame(peer),
              spaces(of: leaderID) == [home]
        else { return ["the Space transfer fixture did not show both helper windows on the current desktop"] }
        let workspaceStart = workspaceWindow.frame
        log()

        if clickingTab {
            phase = "tab click"
            if let failure = clickTab(of: controller, helper: helper, pump: { pump($0) }) { return [failure] }
        }

        phase = "press"
        let grip = CGPoint(x: leaderStart.midX, y: leaderStart.minY + (clientDrag ? 80 : 12))
        postMouse(.mouseMoved, grip)
        pump(0.15)
        postMouse(.leftMouseDown, grip)
        buttonDown = true
        ManagedWindowPress().begin(
            at: NSPoint(x: grip.x, y: primaryTop - grip.y), reachedWindowDock: false, controllers: [controller]
        )
        // Stands in for App.swift's global mouse monitor, which also focuses the pane under every press.
        pump(0.01)
        controller.focusPane(at: NSPoint(x: grip.x, y: primaryTop - grip.y))
        pump(0.15)
        guard controller.isTrackingManagedWindowDrag else {
            let excluded: Set<CGWindowID> = [CGWindowID(workspaceWindow.windowNumber)]
            let pressed = WindowAccess.windowReceivingClick(
                at: NSPoint(x: grip.x, y: primaryTop - grip.y), excluding: excluded
            )
            let serverFrame = (try? WindowAccess.windowServerWindows())?.first { $0.id == leaderID }?.frame
            let leaderManaged = controller.session.windows.first { CFEqual($0.candidate.element, leader) }
            let aligned = leaderManaged.flatMap { controller.session.alignedFrame(for: $0.id) }
            postMouse(.leftMouseUp, grip)
            return [
                "pressing the helper window's title bar did not start following it (pressed \(String(describing: pressed)), "
                    + "leader \(leaderID), AX \(String(describing: try? WindowAccess.frame(leader))), "
                    + "server \(String(describing: serverFrame)), aligned \(String(describing: aligned)))"
            ]
        }
        phase = "drag"
        var point = grip
        for step in 1 ... 20 {
            point = CGPoint(x: grip.x + 6 * CGFloat(step), y: grip.y)
            drag(to: point)
            pump(0.02)
        }
        pump(0.2)
        // macOS can refuse to start an app's own window drag (`performDrag(with:)`) from posted events.
        if let dragged = try? WindowAccess.frame(leader),
           WindowGeometry.fits(dragged, requested: leaderStart, tolerance: 1) {
            postMouse(.leftMouseUp, point)
            buttonDown = false
            pump(0.01)
            controller.finishManagedWindowDrag()
            return ["the fixture's drag did not move the window"
                + (clientDrag ? "; macOS did not start the app's own drag from posted events" : "")]
        }
        phase = "switch"
        if overScreenEdge {
            // macOS switches desktops once a dragged window rests at the screen edge; moving restarts its timer.
            let edgeX = (NSScreen.screens.first?.frame.maxX ?? point.x) - 0.02
            let start = point
            for step in 1 ... 15 {
                point = CGPoint(x: start.x + (edgeX - start.x) * CGFloat(step) / 15, y: start.y)
                drag(to: point)
                pump(0.02)
            }
            pump(4) { shownSpaces().contains(next) }
        } else {
            switchDesktop(right: true)
        }
        for tick in 0 ..< ticks {
            drag(to: CGPoint(x: point.x, y: point.y + CGFloat(tick % 2)))
            pump(0.04)
        }
        phase = "release"
        postMouse(.leftMouseUp, point)
        buttonDown = false
        pump(0.01)
        controller.finishManagedWindowDrag()
        pump(3)
        let workspaceFollowed = spaces(of: CGWindowID(workspaceWindow.windowNumber)).contains(next)

        phase = "home"
        switchDesktop(right: false)
        pump(3) { shownSpaces() == [home] }
        returnedHome = shownSpaces() == [home]
        pump(1)
        phase = "final"
        log()

        var failures: [String] = []
        if spaces(of: leaderID) != [next] {
            failures.append("the dragged window was not carried to the next desktop: \(spaces(of: leaderID).sorted())")
            return failures
        }
        if workspaceFollowed {
            failures.append("the workspace came along to the desktop the dragged window was carried to")
        }
        if !WindowGeometry.fits(workspaceWindow.frame, requested: workspaceStart, tolerance: 1) {
            failures.append("the workspace stayed moved: \(workspaceWindow.frame), started at \(workspaceStart)")
        }
        if let peerFrame = try? WindowAccess.frame(peer),
           !WindowGeometry.fits(peerFrame, requested: peerStart, tolerance: 1) {
            failures.append("the other window stayed moved: \(peerFrame), started at \(peerStart)")
        }
        if !controller.session.windowsOnOtherSpaces.contains(where: { id in
            controller.session.managedByID[id].map { CFEqual($0.candidate.element, leader) } ?? false
        }) {
            failures.append("the carried window is not marked as being on another desktop")
        }
        return failures
    }

    /// Clicks the first tab with real events. Its tracking loop takes the mouse-up, which leaves AppKit expecting one for
    /// the workspace window, as after any click on a tab or button there.
    private static func clickTab(
        of controller: WorkspaceController, helper: WindowSessionSmoke.ActivationHelperProcess,
        pump: (TimeInterval) -> Void
    ) -> String? {
        let workspaceWindow = controller.window
        guard let chrome = workspaceWindow.contentView as? WorkspaceChromeView else {
            return "the fixture could not find its tab bar"
        }
        chrome.layoutSubtreeIfNeeded()
        guard let button = chrome.tabs.arrangedSubviews.lazy.compactMap({
            ($0 as? WorkspaceTabGroup)?.arrangedSubviews.first as? WorkspaceTabButton
        }).first else { return "the fixture has no tab to click" }
        // Another app's window can cover the inactive harness's workspace, and come back in front of it.
        let tab = workspaceWindow.convertToScreen(button.convert(button.bounds, to: nil))
        var covering: CGWindowID?
        for _ in 0 ..< 5 {
            workspaceWindow.orderFrontRegardless()
            pump(0.3)
            covering = WindowAccess.windowReceivingClick(at: NSPoint(x: tab.midX, y: tab.midY), excluding: [])
            if covering == CGWindowID(workspaceWindow.windowNumber) { break }
        }
        guard covering == CGWindowID(workspaceWindow.windowNumber) else {
            let owner = covering.flatMap { id in
                (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first
            }.map { "\($0[kCGWindowOwnerName as String] ?? "?") layer \($0[kCGWindowLayer as String] ?? "?")" }
            return "another window covers the tab to click: \(String(describing: covering)) \(owner ?? "")"
        }
        let point = CGPoint(x: tab.midX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - tab.midY)
        postMouse(.mouseMoved, point)
        pump(0.15)
        postMouse(.leftMouseDown, point)
        usleep(60000)
        postMouse(.leftMouseUp, point)
        pump(0.6)
        // The next press goes to the helper's windows, in front of the workspace again.
        helper.send("raise 1")
        helper.send("raise 0")
        pump(0.5)
        return nil
    }
}
