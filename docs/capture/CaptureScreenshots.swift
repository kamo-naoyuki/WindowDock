import AppKit
import ScreenCaptureKit
import SwiftUI
import WindowDockCore

/// Takes the README screenshots of the real workspace UI holding the fixture applications' windows. Only windows of this
/// process and of the fixtures are composited, so other windows on the screen never appear in the images.
/// Usage: CaptureScreenshots <output folder> <fixture process ID>...
@main
@MainActor
enum CaptureScreenshots {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static let size = NSSize(width: 1120, height: 700)
    private static let margin: CGFloat = 28
    private static var output = URL(fileURLWithPath: ".")
    private static var fixtures: [NSRunningApplication] = []

    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        application.appearance = NSAppearance(named: .aqua)
        let previous = NSWorkspace.shared.frontmostApplication
        Task {
            var status: Int32 = 0
            do {
                try await run()
            } catch {
                fputs("FAIL: \(error.localizedDescription)\n", stderr)
                status = 1
            }
            _ = previous?.activate(options: [])
            exit(status)
        }
        application.run()
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private static func run() async throws {
        let arguments = CommandLine.arguments.dropFirst()
        guard let folder = arguments.first else { throw Failure("no output folder") }
        output = URL(fileURLWithPath: folder)
        fixtures = arguments.dropFirst().compactMap { Int32($0).flatMap(NSRunningApplication.init(processIdentifier:)) }
        guard WindowAccess.isTrusted else { throw Failure("Accessibility permission is needed") }
        guard CGPreflightScreenCaptureAccess() else { throw Failure("Screen Recording permission is needed") }
        guard let screen = NSScreen.screens.first else { throw Failure("no screen") }

        var candidates: [String: WindowCandidate] = [:]
        for application in fixtures {
            for window in WindowAccess.applicationWindows(application) ?? [] { candidates[window.title] = window }
        }
        func candidate(_ title: String) throws -> WindowCandidate {
            guard let candidate = candidates[title] else { throw Failure("no fixture window \(title)") }
            return candidate
        }

        let visible = screen.visibleFrame
        let frame = NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                           width: size.width, height: size.height)
        let backdrop = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        backdrop.isReleasedWhenClosed = false
        backdrop.level = NSWindow.Level(-1)
        backdrop.ignoresMouseEvents = true
        backdrop.contentView = NSHostingView(rootView: LinearGradient(
            colors: [Color(red: 0.72, green: 0.80, blue: 0.93), Color(red: 0.86, green: 0.80, blue: 0.92)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        ))
        backdrop.orderFrontRegardless()

        let guide = "Kyoto travel guide", hotels = "Hotel search", checklist = "Trip checklist"
        let meeting = "Meeting notes", budget = "Trip budget", chat = "Travel group", code = "Trip.swift"
        let order = [guide, checklist, budget, chat, hotels]
        let controller = WorkspaceController(name: "Trip")
        defer {
            _ = controller.session.restoreAll()
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        let session = controller.session
        guard let chrome = controller.window.contentView as? WorkspaceChromeView else { throw Failure("no chrome") }
        // Keeps the images independent of where the real pointer is.
        var pointer = NSPoint(x: -1000, y: -1000)
        chrome.tabPointerLocation = { pointer }
        controller.window.setFrame(frame, display: true)
        controller.setTabHoverPreviewDelay(0)
        for title in order { session.add(try candidate(title)) }
        func id(_ title: String) throws -> UUID {
            let window = try candidate(title)
            guard let id = session.windows.first(where: { $0.candidate.isSameWindow(as: window) })?.id else {
                throw Failure("\(title) is not registered")
            }
            return id
        }
        func show(_ title: String) async throws {
            session.select(try id(title), activate: true)
            controller.reveal()
            await pause(0.8)
        }
        func tabFrame(_ id: UUID) -> NSRect? {
            for view in chrome.tabs.arrangedSubviews where !view.isHidden {
                let frame = controller.window.convertToScreen(view.convert(view.bounds, to: nil))
                if chrome.isPointerOverTab(id, at: NSPoint(x: frame.midX, y: frame.midY)) { return frame }
            }
            return nil
        }
        let full = frame.insetBy(dx: -margin, dy: -margin)
        func strip(_ height: CGFloat) -> NSRect {
            NSRect(x: full.minX, y: full.maxY - height, width: full.width, height: height)
        }

        controller.window.orderFrontRegardless()
        try await show(guide)
        try await capture("tabs", full)

        // Dropping a window onto the tab bar, with the window next to the pointer.
        let dragged = try candidate(code)
        let dropPoint = NSPoint(x: frame.minX + 860, y: frame.maxY - 30)
        try WindowAccess.setFrame(dragged.element, CGRect(
            x: dropPoint.x - 200, y: screen.frame.maxY - dropPoint.y - 4, width: 430, height: 330
        ))
        try WindowAccess.focus(dragged.element, application: dragged.application)
        controller.showWindowDropTarget(at: dropPoint, application: dragged.application, title: dragged.title)
        await pause(0.8)
        try await capture("add-window", strip(420))
        controller.hideWindowDropTarget()
        session.add(dragged)

        // Hovering a tab.
        try await show(guide)
        let hovered = try id(budget)
        if let tab = tabFrame(hovered) {
            pointer = NSPoint(x: tab.midX, y: tab.midY)
            chrome.onTabHover?(hovered, true)
            for _ in 0 ..< 60 where !chrome.isTabPreviewVisible { await pause(0.05) }
            guard chrome.isTabPreviewVisible, let preview = chrome.tabPreviewFrame else { throw Failure("no preview") }
            await pause(0.2)
            try await capture("tab-preview", full.union(preview.insetBy(dx: 0, dy: -margin)))
            chrome.onTabHover?(hovered, false)
            pointer = NSPoint(x: -1000, y: -1000)
        } else { throw Failure("no tab to hover") }

        // Overview of the other tabs.
        controller.setNumberedTabHintsVisible(true)
        controller.showTabOverview()
        await pause(2)
        try await capture("tab-overview", full)
        controller.setNumberedTabHintsVisible(false)

        // Finding a tab by name.
        let search = TabSearchPanel(
            items: WindowSearchItem.entries(for: session, workspaceName: controller.name) { _ in },
            expanded: nil
        )
        controller.bringToFront()
        await pause(0.3)
        search.present(on: controller.window) { _ in }
        await pause(0.7)
        // Without a click, macOS may not activate this process, which leaves its windows behind the fixtures'.
        controller.window.attachedSheet?.level = .floating
        controller.window.attachedSheet?.orderFrontRegardless()
        await pause(0.3)
        try await capture("find-window", full)
        if let sheet = controller.window.attachedSheet { controller.window.endSheet(sheet) }
        await pause(0.6)

        // Panes, with few enough tabs to read their names.
        for title in [hotels, code] { session.remove(try id(title)) }
        session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        session.moveWindow(try id(guide), toCell: 0)
        session.moveWindow(try id(checklist), toCell: 1)
        try await show(guide)
        try await capture("split", full)
        session.splitPane(at: 1, axis: .vertical)
        session.moveWindow(try id(checklist), toCell: 1)
        session.moveWindow(try id(chat), toCell: 2)
        try await show(guide)
        try await capture("panes", full)

        // The three panes as one tab.
        controller.combinePanes()
        controller.reveal()
        await pause(0.8)
        try await capture("combined-tab", strip(230))
        if let group = session.activeGroupID { session.ungroup(group, activate: false) }
        session.setGrid(.single)
        for title in [hotels, code] { session.add(try candidate(title)) }
        session.reorderTabEntries(try [guide, hotels, checklist, budget, chat, code].map(id))

        // Tabs grouped by application, with one application's windows expanded.
        try await show(checklist)
        controller.setGroupsTabsByApp(true)
        chrome.layoutSubtreeIfNeeded()
        await pause(0.3)
        guard let icon = chrome.tabs.arrangedSubviews.first(where: { !$0.isHidden }) as? WorkspaceTabGroup,
              let event = NSEvent.mouseEvent(
                  with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 0,
                  windowNumber: controller.window.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0
              )
        else { throw Failure("no grouped tab") }
        let iconFrame = controller.window.convertToScreen(icon.convert(icon.bounds, to: nil))
        pointer = NSPoint(x: iconFrame.midX, y: iconFrame.midY)
        icon.mouseEntered(with: event)
        for _ in 0 ..< 40 where !chrome.isAppTabChooserShown { await pause(0.05) }
        guard chrome.isAppTabChooserShown else { throw Failure("no window chooser") }
        await pause(0.5)
        try await capture("group-by-app", NSRect(x: full.minX, y: full.maxY - 280, width: full.width, height: 330))
        chrome.dismissAppTabChooser()
        icon.mouseExited(with: event)
        pointer = NSPoint(x: -1000, y: -1000)
        controller.setGroupsTabsByApp(false)

        // Appearance.
        controller.setColorsTabsByApp(true)
        try await show(guide)
        try await capture("tab-colors", strip(230))
        controller.setTabBarPosition(.left)
        try await show(guide)
        try await capture("side-tabs", full)
        controller.setTabBarPosition(.top)
        controller.setColorsTabsByApp(false)
        controller.setShowsTabPanda(true)
        try await show(budget)
        await pause(4)
        try await capture("panda", strip(230))
        controller.setShowsTabPanda(false)

        // The page + opens, with the fixtures instead of this Mac's windows and applications.
        for title in [hotels, code] { session.remove(try id(title)) }
        session.newTab()
        await pause(0.3)
        guard let area = chrome.gridAreas.first else { throw Failure("no pane") }
        let choices = try [hotels, meeting, code].map(candidate)
        var access = WindowAccessClient()
        access.scan = { WindowScan(windows: choices) }
        let applications = fixtures.compactMap { application -> LauncherApplication? in
            guard let url = application.bundleURL else { return nil }
            return LauncherApplication(url: url, name: application.localizedName ?? "", lastUsed: nil,
                                       bundleIdentifier: application.bundleIdentifier)
        }
        area.subviews.forEach { $0.removeFromSuperview() }
        let page = NSHostingView(rootView: NewTabPage(
            access: access, isAvailable: { _ in true }, launch: { _ in [] }, choose: { _ in false },
            applications: { applications }
        ))
        page.sizingOptions = []
        page.frame = area.bounds
        page.autoresizingMask = [.width, .height]
        area.addSubview(page)
        controller.window.orderFrontRegardless()
        await pause(2.5)
        try await capture("new-tab", full)

        // Mouse gesture settings.
        var gestures = MouseGestureConfiguration.defaults
        gestures.isEnabled = true
        let settings = MouseGestureSettingsWindow(configuration: gestures) { _ in }
        let before = Set(NSApp.windows.map(\.windowNumber))
        settings.show()
        await pause(0.8)
        guard let window = NSApp.windows.first(where: { $0.isVisible && !before.contains($0.windowNumber) })
            ?? NSApp.windows.first(where: { $0.isVisible && $0.title == L("マウスジェスチャー") })
        else { throw Failure("no gesture settings window") }
        controller.window.orderOut(nil)
        if let scroll = window.contentView.flatMap(scrollView), let document = scroll.documentView {
            let top = document.isFlipped ? 0 : max(0, document.frame.height - scroll.contentSize.height)
            document.scroll(NSPoint(x: 0, y: top))
        }
        await pause(0.2)
        try await capture("mouse-gestures", window.frame.insetBy(dx: -margin, dy: -margin), only: [window, backdrop])
        window.orderOut(nil)
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap(scrollView).first
    }

    /// Writes the part of the screen inside `area` (AppKit coordinates) with only our own and the fixtures' windows.
    private static func capture(_ name: String, _ area: NSRect, only: [NSWindow]? = nil) async throws {
        guard #available(macOS 14, *) else { throw Failure("macOS 14 or later is needed") }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let screen = NSScreen.screens.first,
              let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() })
        else { throw Failure("no display") }
        let own = Set(fixtures.map(\.processIdentifier) + [ProcessInfo.processInfo.processIdentifier])
        let numbers = only.map { Set($0.map { CGWindowID($0.windowNumber) }) }
        let windows = content.windows.filter { window in
            guard let process = window.owningApplication?.processID, own.contains(process) else { return false }
            return numbers.map { $0.contains(window.windowID) } ?? true
        }
        let area = area.intersection(screen.frame)
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = CGRect(x: area.minX, y: screen.frame.maxY - area.maxY,
                                          width: area.width, height: area.height)
        configuration.width = Int(area.width * 2)
        configuration.height = Int(area.height * 2)
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, including: windows), configuration: configuration
        )
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw Failure("could not encode \(name)")
        }
        try png.write(to: output.appendingPathComponent("\(name).png"))
        print("captured \(name)")
    }
}
