import AppKit
import PDFKit
import QuartzCore
import SwiftUI
import WindowDockCore

private final class TabLayoutDragInfo: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingSource: Any?
    let draggingDestinationWindow: NSWindow?
    var draggingLocation: NSPoint

    init(board: NSPasteboard, source: NSButton?, window: NSWindow, location: NSPoint) {
        draggingPasteboard = board
        draggingSource = source
        draggingDestinationWindow = window
        draggingLocation = location
    }

    var draggingSourceOperationMask: NSDragOperation { .move }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight = .none
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions, for view: NSView?,
        classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}

private final class TitlebarControlProbe: NSButton {
    var mouseDownCount = 0

    override func mouseDown(with event: NSEvent) {
        mouseDownCount += 1
    }
}

private final class TabBarTrackingEvent: NSEvent {
    var area: NSTrackingArea?
    override var trackingArea: NSTrackingArea? { area }
}

private final class TabCloseProbe: NSObject {
    var remove: (Int) -> Void = { _ in }
    @objc func click(_ sender: NSButton) { remove(sender.tag) }
}

private final class TabSelectProbe: NSObject {
    var tags: [Int] = []
    @objc func select(_ sender: NSButton) { tags.append(sender.tag) }
}

/// Starts a real file drag from its own window, as Finder does. Runs in `--file-drag-helper`, another application.
private final class FileDragSource: NSView, NSDraggingSource {
    let file: URL
    private var dragging = false
    var onBegin: (() -> Void)?
    var onEnter: (() -> Void)?
    var onEnd: ((NSDragOperation) -> Void)?

    init(file: URL) {
        self.file = file
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    /// Refuses its own file, so the drag can come back to the pane without dropping it anywhere.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onEnter?()
        return []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { [] }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { dragging = false }

    override func mouseDragged(with event: NSEvent) {
        guard !dragging else { return }
        dragging = true
        onBegin?()
        let item = NSDraggingItem(pasteboardWriter: file as NSURL)
        item.setDraggingFrame(bounds, contents: NSImage(size: bounds.size))
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(
        _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation { .copy }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onEnd?(operation)
    }
}

/// Lies beneath a real drag and refuses it, so the drag never reaches the user's own windows. A drag held over a
/// background window brings that window forward, so whatever lies beneath the path may end up taking the drop.
private final class RefusingDropView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { [] }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { [] }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { false }
}

/// Lines a child process prints, collected off the main thread while the main thread pumps events.
private final class ChildProcessOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""

    func append(_ data: Data) {
        lock.lock()
        text += String(decoding: data, as: UTF8.self)
        lock.unlock()
    }

    var lines: [String] {
        lock.lock()
        defer { lock.unlock() }
        return text.split(separator: "\n").map(String.init)
    }
}

private final class PaneCellProbe: NSView {
    var mouseDownCount = 0

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        mouseDownCount += 1
    }
}

/// Lets a fixture reach above the menu bar so any item can be placed under the pointer.
private final class UnconstrainedWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class FrameChangeProbe: WorkspaceBackgroundView {
    var onPrepare: ((NSRect, NSRect) -> Void)?
    var onPrepared: (() -> Void)?
    var finishedChanges = 0

    override func prepareForFrameChange(to frame: NSRect) {
        if let window { onPrepare?(window.frame, frame) }
        super.prepareForFrameChange(to: frame)
        onPrepared?()
    }

    override func finishFrameChange() {
        super.finishFrameChange()
        finishedChanges += 1
    }
}

/// Runs a check inside the next top-level menu's tracking loop and then closes the menu.
@MainActor
private final class MenuTrackingProbe: NSObject {
    private var during: ((NSMenu) -> Void)?
    private var menu: NSMenu?
    private var fallback: NSMenu?

    /// Returns whether the menu opened and the check ran while it was tracking.
    func run(fallback: NSMenu?, open: () -> Void, during: @escaping (NSMenu) -> Void) -> Bool {
        self.during = during
        self.fallback = fallback
        menu = nil
        NotificationCenter.default.addObserver(
            self, selector: #selector(began(_:)), name: NSMenu.didBeginTrackingNotification, object: nil
        )
        defer { NotificationCenter.default.removeObserver(self) }
        // Never leave a menu open waiting for a person if tracking was not reported.
        let guardTimer = Timer(
            timeInterval: 3, target: self, selector: #selector(cancelFallback), userInfo: nil, repeats: false
        )
        RunLoop.main.add(guardTimer, forMode: .common)
        defer { guardTimer.invalidate() }
        open()
        let ran = self.during == nil
        self.during = nil
        return ran
    }

    @objc private func began(_ note: Notification) {
        guard menu == nil, let menu = note.object as? NSMenu, menu.supermenu == nil else { return }
        self.menu = menu
        let timer = Timer(timeInterval: 0.05, target: self, selector: #selector(inspect), userInfo: nil, repeats: false)
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func inspect() {
        guard let menu, let during else { return }
        self.during = nil
        during(menu)
        menu.cancelTracking()
    }

    @objc private func cancelFallback() {
        (menu ?? fallback)?.cancelTracking()
    }
}

@main
enum TabLayoutSmoke {
    /// Standalone smoke: leave the pointer still while each fixture places a control underneath it.
    @MainActor
    private static func checkBackgroundHoverHelp(detached: Bool, workspaceName: Bool) -> String? {
        let name = "Hover fixture workspace"
        let controller = WorkspaceController(name: name)
        guard let chrome = controller.window.contentView as? WorkspaceChromeView else { return "missing chrome" }
        let host = controller.window
        host.delegate = nil
        defer {
            controller.quitting = true
            chrome.setAutoHideTabBar(false)
            host.orderOut(nil)
        }
        let appAndTitle = "Grouped windows · Fixture App — First document | Another App — Second document | Notes — Last document"
        let tab = chrome.appendTab(title: "Hover document", toolTip: appAndTitle, selected: true)
        func pump(for seconds: TimeInterval, until done: () -> Bool = { false }) {
            let deadline = Date().addingTimeInterval(seconds)
            while !done(), Date() < deadline {
                if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.02),
                                               inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
            }
        }
        host.orderFrontRegardless()
        pump(for: 0.15)
        chrome.setAutoHideTabBar(detached)
        let view = workspaceName ? chrome.workspaceButton : tab.select
        let expected = workspaceName ? name : appAndTitle
        guard let window = view.window else { return "missing toolbar window" }
        window.contentView?.layoutSubtreeIfNeeded()
        func placeUnderPointer() {
            let center = window.convertPoint(toScreen: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY),
                                                                    to: nil))
            let mouse = NSEvent.mouseLocation
            host.setFrameOrigin(NSPoint(
                x: host.frame.minX + mouse.x - center.x,
                y: host.frame.minY + mouse.y - center.y
            ))
            chrome.updateToolbarPanelFrame()
        }
        placeUnderPointer()
        chrome.setAutoHiddenToolbarVisible(detached)
        var lastTip = ""
        func showsExpectedTip() -> Bool {
            NSApp.windows.contains { tip in
                guard tip is NSPanel, tip !== window, tip.isVisible, let content = tip.contentView else { return false }
                // Read the painted text, including wrapped titles and the native workspace-name tooltip.
                lastTip = PDFDocument(data: content.dataWithPDF(inside: content.bounds))?.string ?? ""
                return lastTip.split(whereSeparator: \.isWhitespace).joined(separator: " ").contains(expected)
            }
        }
        pump(for: 2.5, until: showsExpectedTip)
        guard showsExpectedTip(), !NSApp.isActive, (tab.close.alphaValue > 0) == !workspaceName else {
            let hit = window.contentView?.superview?.hitTest(window.mouseLocationOutsideOfEventStream)
            return "Expected inactive hover ‘\(expected)’ (detached=\(detached), hit=\((hit as? NSButton)?.title ?? "-"), displayed=\(lastTip), × opacity=\(tab.close.alphaValue))"
        }
        guard !workspaceName else { return nil }
        // The tab can disappear beneath a stationary pointer without receiving a mouse exit.
        if detached {
            chrome.hideAutoHiddenToolbar()
        } else {
            host.orderOut(nil)
        }
        pump(for: 0.5) { !showsExpectedTip() }
        if showsExpectedTip() { return "Tab title tip outlived its tab (detached=\(detached))" }
        if detached {
            chrome.setAutoHiddenToolbarVisible(true)
        } else {
            host.orderFrontRegardless()
        }
        placeUnderPointer()
        pump(for: 0.15)
        // The pointer hasn't moved. Deliver the next entry explicitly rather than relying on ordering in to send it.
        tab.view.mouseEntered(with: TabBarTrackingEvent())
        pump(for: 2.5, until: showsExpectedTip)
        guard showsExpectedTip() else {
            let hit = window.contentView?.superview?.hitTest(window.mouseLocationOutsideOfEventStream)
            let front = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
            return "No tip on re-hover (detached=\(detached), hovered=\(tab.view.isHovered), front=\(front == window.windowNumber), hit=\(String(describing: hit)))"
        }
        let cover = NSPanel(contentRect: window.convertToScreen(view.convert(view.bounds, to: nil)),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        cover.level = .popUpMenu
        cover.orderFrontRegardless()
        defer { cover.orderOut(nil) }
        pump(for: 0.5) { !showsExpectedTip() }
        return showsExpectedTip() ? "Tab title tip outlived the covered tab (detached=\(detached))" : nil
    }

    /// Standalone smoke: the warning mark shows its message under the still pointer and leaves the panes' size alone.
    @MainActor
    private static func checkWarningMarkHoverHelp(detached: Bool) -> String? {
        let controller = WorkspaceController(name: "Warning fixture workspace")
        guard let chrome = controller.window.contentView as? WorkspaceChromeView else { return "missing chrome" }
        let host = controller.window
        host.delegate = nil
        defer {
            controller.quitting = true
            chrome.setAutoHideTabBar(false)
            host.orderOut(nil)
        }
        func pump(for seconds: TimeInterval, until done: () -> Bool = { false }) {
            let deadline = Date().addingTimeInterval(seconds)
            while !done(), Date() < deadline {
                if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.02),
                                               inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
            }
        }
        host.orderFrontRegardless()
        pump(for: 0.15)
        chrome.setAutoHideTabBar(detached)
        chrome.layoutSubtreeIfNeeded()
        let panes = chrome.stage.frame
        let message = "Fixture App’s window does not fit its pane"
        controller.showNotice(.attention(message))
        chrome.setAutoHiddenToolbarVisible(detached)
        let mark = chrome.noticeMark
        guard let window = mark.window else { return "missing toolbar window" }
        window.contentView?.layoutSubtreeIfNeeded()
        chrome.layoutSubtreeIfNeeded()
        if chrome.stage.frame != panes {
            return "A warning resized the panes (detached=\(detached)): \(chrome.stage.frame) from \(panes)"
        }
        let center = window.convertPoint(toScreen: mark.convert(NSPoint(x: mark.bounds.midX, y: mark.bounds.midY),
                                                                to: nil))
        let mouse = NSEvent.mouseLocation
        host.setFrameOrigin(NSPoint(x: host.frame.minX + mouse.x - center.x, y: host.frame.minY + mouse.y - center.y))
        chrome.updateToolbarPanelFrame()
        pump(for: 0.15)
        mark.mouseEntered(with: TabBarTrackingEvent())
        var lastTip = ""
        func showsMessage() -> Bool {
            NSApp.windows.contains { tip in
                guard tip is NSPanel, tip !== window, tip.isVisible, let content = tip.contentView else { return false }
                lastTip = PDFDocument(data: content.dataWithPDF(inside: content.bounds))?.string ?? ""
                return lastTip.split(whereSeparator: \.isWhitespace).joined(separator: " ").contains(message)
            }
        }
        pump(for: 2.5, until: showsMessage)
        guard showsMessage() else {
            let hit = window.contentView?.superview?.hitTest(window.mouseLocationOutsideOfEventStream)
            return "Warning mark showed no message (detached=\(detached), hidden=\(mark.isHiddenOrHasHiddenAncestor), hit=\(String(describing: hit)), displayed=\(lastTip))"
        }
        controller.showNotice(.information("Normal tab"))
        pump(for: 0.5) { !showsMessage() }
        return showsMessage() ? "The warning message outlived its mark (detached=\(detached))" : nil
    }

    /// Standalone smoke: like the hover-help check, moves each glowing item under the still pointer in turn.
    @MainActor
    private static func checkHoverGlow(_ root: some View, size: NSSize, items names: [String],
                                       disabled: Set<String> = []) -> [String] {
        let host = NSHostingView(rootView: root.frame(width: size.width, height: size.height)
            .environment(\.accessibilityEnabled, true))
        let window = UnconstrainedWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                         backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.contentView = host
        defer { window.close() }
        func pump(for seconds: TimeInterval, until done: () -> Bool = { false }) {
            let deadline = Date().addingTimeInterval(seconds)
            while !done(), Date() < deadline {
                if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.02),
                                               inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
            }
        }
        // The glow's border runs along each item's edge; a neighbor's glow can reach its side edges.
        func edgeColor(_ frame: NSRect) -> NSColor? {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let point = host.convert(NSPoint(x: frame.midX, y: frame.maxY - 1), from: nil)
            let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
            let y = host.isFlipped ? point.y : host.bounds.height - point.y
            return bitmap.colorAt(x: Int(point.x * scale), y: Int(y * scale))?.usingColorSpace(.deviceRGB)
        }
        func distance(_ a: NSColor?, _ b: NSColor?) -> CGFloat {
            guard let a, let b else { return 0 }
            return abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent)
                + abs(a.blueComponent - b.blueComponent)
        }
        func move(by offset: NSPoint) {
            window.setFrameOrigin(NSPoint(x: window.frame.minX + offset.x, y: window.frame.minY + offset.y))
        }
        // Each item is a button whose label carries the glow. SwiftUI doesn't list a ScrollView's content as
        // accessibility children, but hit-testing reaches it.
        func itemFrames() -> [NSRect] {
            host.layoutSubtreeIfNeeded()
            var found: [String: NSRect] = [:]
            for y in stride(from: 4.0, to: size.height, by: 12) {
                for x in stride(from: 4.0, to: size.width, by: 12) {
                    let point = window.convertPoint(toScreen: NSPoint(x: x, y: y))
                    let node = host.accessibilityHitTest(point) as AnyObject?
                    guard node?.accessibilityRole?() == .button,
                          let label = node?.accessibilityLabel?() ?? node?.accessibilityTitle?(),
                          let name = names.first(where: label.contains), let frame = node?.accessibilityFrame?()
                    else { continue }
                    found[name] = window.convertFromScreen(frame)
                }
            }
            return names.compactMap { found[$0] }
        }
        let away = NSPoint(x: NSEvent.mouseLocation.x + 2000, y: NSEvent.mouseLocation.y + 2000)
        window.setFrameOrigin(away)
        window.orderFrontRegardless()
        pump(for: 3) { itemFrames().count == names.count }
        pump(for: 0.3)
        let frames = itemFrames()
        guard frames.count == names.count else { return ["expected \(names) to glow, found \(frames.count) items"] }
        let visible = host.convert(host.bounds, to: nil)
        guard frames.allSatisfy({ visible.contains($0) }) else { return ["\(names) are clipped in the fixture"] }
        let resting = frames.map(edgeColor)
        func glowing() -> [Bool] { zip(frames, resting).map { distance(edgeColor($0), $1) > 0.3 } }
        var failures: [String] = []
        for (index, name) in names.enumerated() {
            let expected = frames.indices.map { $0 == index && !disabled.contains(name) }
            var hovered: [Bool] = []
            var left: [Bool] = []
            // Retry if the pointer was moved during the check.
            for _ in 0 ..< 3 {
                let mouse = NSEvent.mouseLocation
                let center = window.convertPoint(toScreen: NSPoint(x: frames[index].midX, y: frames[index].midY))
                move(by: NSPoint(x: mouse.x - center.x, y: mouse.y - center.y))
                guard window.convertToScreen(frames[index]).contains(mouse) else {
                    failures.append("couldn't place \(name) under the pointer")
                    break
                }
                pump(for: 2) {
                    hovered = glowing()
                    return hovered == expected
                }
                pump(for: 0.3)
                hovered = glowing()
                move(by: NSPoint(x: 600, y: 0))
                pump(for: 2) {
                    left = glowing()
                    return !left.contains(true)
                }
                window.setFrameOrigin(away)
                if (hovered == expected && !left.contains(true)) || NSEvent.mouseLocation == mouse { break }
            }
            if hovered != expected {
                failures.append("hovering \(name) made \(hovered) of \(names) glow (frame \(frames[index]))")
            }
            if left.contains(true) {
                failures.append("\(left) of \(names) kept glowing after the pointer left \(name)")
            }
        }
        if NSApp.isActive { failures.append("hover glow fixture should stay inactive") }
        return failures
    }

    /// The installed apps wrap into columns, scroll vertically with the page, and a plain click still opens one app.
    /// Selected apps open together, or are registered to add their new windows automatically. A right-click or
    /// Control-click shows a Dock-like menu at once without reading the Dock's; its Show Dock Menu item shows the
    /// app's own Dock menu.
    @MainActor
    private static func checkLauncherGrid() async -> [String] {
        /// Records what the page asks of Accessibility off the main thread.
        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [String] = []
            func record(_ value: String) {
                lock.lock()
                values.append(value)
                lock.unlock()
            }

            var recorded: [String] {
                lock.lock()
                defer { lock.unlock() }
                return values
            }
        }
        guard let runningID = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier).first else {
            return ["the search fixture needs a running app"]
        }
        let apps = (1 ... 13).map {
            LauncherApplication(url: URL(fileURLWithPath: "/Fixture\($0).app"), name: "Fixture \($0)", lastUsed: nil,
                                bundleIdentifier: $0 == 1 ? runningID : nil)
        }
        var launched: [URL] = []
        var chosen: [[String]] = []
        var switched: [String] = []
        let searchItems = ["Café", "Notes"].map { title in
            WindowSearchItem(title: title, kind: .tab("Elsewhere")) { switched.append(title) }
        }
        var registered: [[URL]] = []
        var dockChoices: [(path: DockMenuPath, url: URL)] = []
        let offMain = Recorder()
        let existing = WindowCandidate(element: AXUIElementCreateApplication(930_000), application: .current,
                                       title: "Existing window")
        let runningWindow = WindowCandidate(element: AXUIElementCreateApplication(930_001), application: .current,
                                            title: "Window A")
        let dockItems: [DockMenuItem] = [
            DockMenuItem(title: "Window A", isChecked: true), .separator,
            DockMenuItem(title: "New Window"), DockMenuItem(title: "Profiles", performsAction: false),
            DockMenuItem(title: "Profile 1"), .separator,
            DockMenuItem(title: "Options", performsAction: false,
                         submenu: [DockMenuItem(title: "Keep in Dock"), DockMenuItem(title: "Show in Finder")]),
            .separator, DockMenuItem(title: "Quit"), DockMenuItem(title: "Force Quit", isAlternate: true),
        ]
        var access = WindowAccessClient()
        access.isTrusted = { true }
        access.scan = { WindowScan(windows: [existing]) }
        // Fixture 1 runs with one window and is in the Dock; the other fixtures are neither.
        access.runningApplication = { $0 == apps[0].url ? .current : nil }
        access.applicationWindows = { _ in [runningWindow] }
        access.hasDockItem = { $0 == apps[0].url }
        access.dockMenu = {
            offMain.record("read Dock menu")
            return $0 == apps[0].url ? dockItems : nil
        }
        access.focus = { element, _ in
            offMain.record(CFEqual(element, runningWindow.element) ? "focus Window A" : "focus another window")
        }
        let autoGroup = AutoGroupPageModel()
        autoGroup.isAvailable = true
        autoGroup.register = {
            registered.append($0)
            return true
        }
        let page = NewTabPage(
            access: access, isAvailable: { _ in true },
            launch: { url in
                launched.append(url)
                if url == apps[4].url { throw CocoaError(.executableLoad) }
                return [WindowCandidate(element: AXUIElementCreateApplication(pid_t(920_000 + launched.count)),
                                        application: .current, title: url.lastPathComponent)]
            },
            choose: {
                chosen.append($0.map(\.title).sorted())
                return true
            },
            searchItems: { searchItems },
            chooseDockMenuItem: { path, _, url in
                dockChoices.append((path, url))
                return [WindowCandidate(element: AXUIElementCreateApplication(910_900), application: .current,
                                        title: "Dock window")]
            }, applications: { apps }, autoGroup: autoGroup
        )
        let size = NSSize(width: 420, height: 360)
        let host = NSHostingView(rootView: page.frame(width: size.width, height: size.height)
            .environment(\.accessibilityEnabled, true))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        func settle() async {
            try? await Task.sleep(nanoseconds: 60_000_000)
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        // SwiftUI doesn't list a ScrollView's content as accessibility children, but hit-testing reaches it.
        func buttons() -> [String: (node: AnyObject, frame: NSRect)] {
            var found: [String: (node: AnyObject, frame: NSRect)] = [:]
            for y in stride(from: 3.0, to: size.height, by: 9) {
                for x in stride(from: 3.0, to: size.width, by: 9) {
                    let node = host.accessibilityHitTest(window.convertPoint(toScreen: NSPoint(x: x, y: y)))
                        as AnyObject?
                    guard let node, node.accessibilityRole?() == .button,
                          let label = node.accessibilityLabel?() ?? node.accessibilityTitle?(), !label.isEmpty,
                          found[label] == nil, let frame = node.accessibilityFrame?() else { continue }
                    found[label] = (node, window.convertFromScreen(frame))
                }
            }
            return found
        }
        func descendants(of view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants(of: $0) } }
        var scroll: NSScrollView?
        for _ in 0 ..< 60 where scroll == nil {
            await settle()
            scroll = descendants(of: host).compactMap { $0 as? NSScrollView }.first {
                ($0.documentView?.bounds.height ?? 0) > $0.contentSize.height + 40
            }
        }
        guard let scroll, let document = scroll.documentView else {
            return ["the installed apps did not scroll vertically with the page"]
        }
        /// Scrolls the page from the top until the button is wholly visible.
        func reveal(_ label: String) async -> (node: AnyObject, frame: NSRect)? {
            let range = max(0, document.bounds.height - scroll.contentSize.height)
            for offset in Array(stride(from: 0, to: range, by: 40)) + [range] {
                document.scroll(NSPoint(x: 0, y: document.isFlipped ? offset : range - offset))
                await settle()
                if let button = buttons()[label], NSRect(origin: .zero, size: size).contains(button.frame) {
                    return button
                }
            }
            return nil
        }
        func press(_ label: String) async -> Bool {
            guard let button = await reveal(label) else { return false }
            return button.node.isAccessibilityEnabled?() == true && button.node.accessibilityPerformPress?() == true
        }
        func commandClick(_ label: String) async -> Bool {
            await click(label, down: .leftMouseDown, up: .leftMouseUp, modifiers: .command)
        }
        func click(_ label: String, down: NSEvent.EventType, up: NSEvent.EventType,
                   modifiers: NSEvent.ModifierFlags) async -> Bool {
            guard let frame = await reveal(label)?.frame else { return false }
            for type in [up, down] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: frame.midX, y: frame.midY), modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1
                ) else { return false }
                NSApp.postEvent(event, atStart: true)
            }
            while let event = NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp],
                                              until: .distantPast, inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
            return true
        }
        func waitFor(_ condition: () -> Bool) async -> Bool {
            for _ in 0 ..< 60 {
                if condition() { return true }
                await settle()
            }
            return condition()
        }

        var failures: [String] = []
        guard let field = descendants(of: host).compactMap({ $0 as? NSTextField }).first(where: \.isEditable) else {
            return ["the new tab page had no search field"]
        }
        func search(_ query: String) async -> NSTextView? {
            guard window.makeFirstResponder(field),
                  let editor = field.currentEditor() as? NSTextView else { return nil }
            editor.insertText(query, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            await settle()
            return editor
        }
        guard await search("  elsewhere  ") != nil,
              let second = buttons()["\(L("登録済みのタブ")): \(searchItems[1].label)"],
              second.node.accessibilityPerformPress?() == true,
              await waitFor({ switched == ["Notes"] }) else {
            return ["searching by workspace on the new tab page did not switch to the chosen result"]
        }
        guard let editor = await search("cafe"), buttons()["\(L("登録済みのタブ")): \(searchItems[0].label)"] != nil,
              buttons()["\(L("登録済みのタブ")): \(searchItems[1].label)"] == nil else {
            return ["the new tab search did not narrow the results by title"]
        }
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        guard await waitFor({ switched == ["Notes", "Café"] }), chosen.isEmpty, launched.isEmpty else {
            return ["Return in new tab search did not switch without adding or launching a window"]
        }
        guard await search("existing") != nil,
              buttons()["\(L("未登録のウィンドウ")): \(existing.label)"]?.node.accessibilityPerformPress?() == true,
              await waitFor({ chosen == [[existing.title]] }), launched.isEmpty else {
            return ["selecting an unregistered window result did not add that window"]
        }
        chosen.removeAll()
        guard await search("fixture 1") != nil else { return ["could not search for the running app"] }
        let appButtons = buttons()
        let runningResult = "\(L("起動中のアプリ")): \(L("%@ — 新規ウィンドウを開く", apps[0].name))"
        guard appButtons["\(L("未起動のアプリ")): Fixture 1"] == nil,
              appButtons["\(L("未起動のアプリ")): Fixture 10"] != nil,
              appButtons[runningResult]?.node.accessibilityPerformPress?() == true,
              await waitFor({ launched == [apps[0].url] && chosen == [["Fixture1.app"]] }) else {
            return ["a running app without a matching window result could not open a new window from search"]
        }
        launched.removeAll()
        chosen.removeAll()
        guard let appEditor = await search("fixture 10") else { return ["could not search for the unlaunched app"] }
        appEditor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        guard await waitFor({ launched == [apps[9].url] && chosen == [["Fixture10.app"]] }) else {
            return ["Return did not launch the first matching unlaunched app and add its window"]
        }
        launched.removeAll()
        chosen.removeAll()
        let expanded = TabSearchPanel.ExpandedSearch(access: access, isAvailable: { _ in true },
                                                     choose: { chosen.append([$0.title]) },
                                                     launch: { launched.append($0) },
                                                     applications: { apps })
        let find = TabSearchPanel(items: [], expanded: expanded)
        find.present(on: window) { selected in
            if window.attachedSheet == nil { selected?.select() }
        }
        guard let content = window.attachedSheet?.contentView,
              let searchField = descendants(of: content).compactMap({ $0 as? NSSearchField }).first,
              let table = descendants(of: content).compactMap({ $0 as? NSTableView }).first else {
            return ["expanded Find Window did not present on an empty workspace"]
        }
        searchField.stringValue = "Fixture 1"
        find.filterResults(for: searchField.stringValue)
        guard await waitFor({ table.numberOfRows == 5 }),
              (table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSTextField)?.stringValue == runningResult
        else { return ["expanded Find Window did not apply the current query to the asynchronously loaded apps"] }
        searchField.stringValue = "existing"
        find.filterResults(for: searchField.stringValue)
        guard find.filteredResultCount == 1,
              let add = descendants(of: content).compactMap({ $0 as? NSButton }).first(where: { $0.title == L("追加") })
        else { return ["expanded Find Window did not offer to add the matching unregistered window"] }
        add.performClick(nil)
        guard await waitFor({ chosen == [[existing.title]] }), launched.isEmpty else {
            return ["expanded Find Window did not add the chosen window after dismissing the sheet: "
                + "attached=\(window.attachedSheet != nil), selected=\(table.selectedRow), chosen=\(chosen)"]
        }
        chosen.removeAll()
        guard let one = await reveal("Fixture 1")?.frame, let two = buttons()["Fixture 2"]?.frame else {
            return ["the installed apps grid did not show its first apps"]
        }
        if abs(one.midY - two.midY) > 1 || two.minX <= one.maxX {
            failures.append("the first installed apps were not laid out side by side: \(one) \(two)")
        }
        guard await reveal("Fixture 13") != nil else { return failures + ["could not scroll to the thirteenth app"] }
        let wrapped = buttons().contains { label, button in
            label.hasPrefix("Fixture ") && label != "Fixture 1" && abs(button.frame.minX - one.minX) < 1
        }
        if !wrapped { failures.append("the installed apps did not wrap onto another row") }
        let pressedLast = await press("Fixture 13")
        let launchedLast = await waitFor { launched == [apps[12].url] && chosen == [["Fixture13.app"]] }
        if !pressedLast || !launchedLast {
            failures.append("could not launch the thirteenth app and add its window: \(launched) \(chosen)")
        }

        // A failed launch keeps the open windows to choose from instead.
        launched.removeAll()
        guard await press("Fixture 5"), await waitFor({ launched == [apps[4].url] }) else {
            return failures + ["could not try to open an app that fails to launch"]
        }
        for _ in 0 ..< 10 { await settle() }
        if await reveal(existing.label) == nil {
            failures.append("a failed launch removed the open windows from the new tab")
        }

        launched.removeAll()
        chosen.removeAll()
        let selectedOne = await commandClick("Fixture 1")
        guard selectedOne, launched.isEmpty, await press("Fixture 2"),
              await press(L("%d個のアプリで新しいウィンドウを開く", 2)),
              await waitFor({ chosen == [["Fixture1.app", "Fixture2.app"]] })
        else {
            return failures + ["Command-click didn't select apps, or the selected apps weren't opened together: "
                + "launched \(launched), added \(chosen)"]
        }
        if Set(launched) != [apps[0].url, apps[1].url] { failures.append("opened the wrong apps: \(launched)") }
        if await reveal(L("アプリを複数選択")) == nil {
            failures.append("opening the selected apps did not leave multi-select mode")
        }

        launched.removeAll()
        guard await press(L("アプリを複数選択")), await press("Fixture 3"), await press("Fixture 4"),
              await press(L("%d個のアプリの新しいウィンドウを自動でこのワークスペースに追加", 2))
        else { return failures + ["could not register the selected apps to add their new windows automatically"] }
        if registered != [[apps[2].url, apps[3].url]] || !launched.isEmpty {
            failures.append("registering selected apps did not pass them without launching: \(registered) \(launched)")
        }
        if await reveal(L("アプリを複数選択")) == nil {
            failures.append("registering the selected apps did not leave multi-select mode")
        }

        // A failed launch keeps the open windows to choose from instead.
        launched.removeAll()
        guard await press(L("アプリを複数選択")), await press("Fixture 5"), await press("Fixture 6"),
              await press(L("%d個のアプリで新しいウィンドウを開く", 2)),
              await waitFor({ Set(launched) == [apps[4].url, apps[5].url] })
        else { return failures + ["could not open a failing app together with another app"] }
        for _ in 0 ..< 10 { await settle() }
        let opened = "\(existing.application.localizedName ?? "App") — Fixture6.app"
        let keptExisting = await reveal(existing.label) != nil
        let showedOpened = await reveal(opened) != nil
        let selectedOpened = await reveal(L("%d件を追加", 1)) != nil
        if !keptExisting || !showedOpened || !selectedOpened {
            failures.append("after one of the selected apps failed to open, the new tab showed existing "
                + "\(keptExisting), opened \(showedOpened), opened selected \(selectedOpened)")
        }

        /// Right-clicks and Control-clicks apps, and chooses an item from the menu each shows.
        func checkDockMenus() async -> [String] {
            // Menu tracking notifications and its timers arrive on the main thread.
            final class Tracking: @unchecked Sendable {
                var menus: [NSMenu] = []
                var pick: (NSMenu) -> NSMenuItem? = { _ in nil }
            }
            let tracking = Tracking()
            let observer = NotificationCenter.default.addObserver(
                forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil
            ) { note in
                guard let menu = note.object as? NSMenu, menu.supermenu == nil else { return }
                tracking.menus.append(menu)
                // The menu tracks in a nested run loop, so choose from it with a timer that runs there.
                let timer = Timer(timeInterval: 0.05, repeats: false) { _ in
                    if let item = tracking.pick(menu), let owner = item.menu {
                        owner.performActionForItem(at: owner.index(of: item))
                    }
                    menu.cancelTracking()
                }
                RunLoop.main.add(timer, forMode: .common)
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            func describe(_ menu: NSMenu) -> [String] {
                menu.items.map { item in
                    if item.isSeparatorItem { return "-" }
                    var inert = !item.isEnabled
                    if #available(macOS 14, *) { inert = inert || item.isSectionHeader }
                    return item.title + (inert ? " (inert)" : "") + (item.state == .on ? " ✓" : "")
                        + (item.isAlternate && item.keyEquivalentModifierMask == .option ? " (⌥)" : "")
                        + (item.submenu.map { " ▸ " + describe($0).joined(separator: ", ") } ?? "")
                }
            }

            var failures: [String] = []
            launched.removeAll()
            chosen.removeAll()
            // The test process stands in for Fixture 1, so never choose Hide, Quit or Force Quit.
            tracking.pick = { $0.items.first { $0.title == "Window A" } }
            guard await click("Fixture 1", down: .rightMouseDown, up: .rightMouseUp, modifiers: []),
                  await waitFor({ tracking.menus.count == 1 && offMain.recorded.contains("focus Window A") })
            else {
                return ["right-clicking a running app didn't show its windows or focus the chosen one: "
                    + "menus \(tracking.menus.map(describe)), recorded \(offMain.recorded)"]
            }
            let standard = ["Window A", "-", L("新規ウィンドウ"), L("Finderに表示"), L("Dock のメニューを表示"), "-",
                            L("非表示"), L("終了"), L("強制終了") + " (⌥)"]
            if describe(tracking.menus[0]) != standard {
                failures.append("a running app's menu was \(describe(tracking.menus[0])), not \(standard)")
            }
            for _ in 0 ..< 5 { await settle() }
            if offMain.recorded != ["focus Window A"] || !chosen.isEmpty || !launched.isEmpty {
                failures.append("the right-click menu read the Dock menu or opened a window: "
                    + "recorded \(offMain.recorded), added \(chosen), launched \(launched)")
            }

            tracking.pick = { menu in
                menu.items.first { $0.title == L("Dock のメニューを表示") } ?? menu.items.first { $0.title == "Profile 1" }
            }
            guard await click("Fixture 1", down: .leftMouseDown, up: .leftMouseUp, modifiers: .control),
                  await waitFor({ tracking.menus.count == 3 && chosen == [["Dock window"]] })
            else {
                return failures + ["Show Dock Menu after a Control-click didn't show the Dock menu or add the chosen "
                    + "item's window: menus \(tracking.menus.map(describe)), chose \(dockChoices), added \(chosen)"]
            }
            let mirrored = ["Window A ✓", "-", "New Window", "Profiles (inert)", "Profile 1", "-",
                            "Options ▸ Keep in Dock, Show in Finder", "-", "Quit", "Force Quit (⌥)"]
            if describe(tracking.menus[2]) != mirrored {
                failures.append("the Dock menu was mirrored as \(describe(tracking.menus[2])), not \(mirrored)")
            }
            if dockChoices.map(\.path) != [DockMenuPath(indices: [4], in: dockItems)]
                || dockChoices.map(\.url) != [apps[0].url] {
                failures.append("Show Dock Menu chose \(dockChoices) instead of Fixture 1's Profile 1")
            }

            dockChoices.removeAll()
            tracking.pick = { menu in
                menu.items.first { $0.title == L("Dock のメニューを表示") }
                    ?? menu.items.first { $0.title == "Options" }?.submenu?.items.last
            }
            guard await click("Fixture 1", down: .rightMouseDown, up: .rightMouseUp, modifiers: []),
                  await waitFor({ tracking.menus.count == 5 && !dockChoices.isEmpty })
            else { return failures + ["choosing from the Dock menu's submenu did nothing: \(dockChoices)"] }
            if dockChoices.map(\.path) != [DockMenuPath(indices: [6, 1], in: dockItems)] {
                failures.append("choosing from the Dock menu's submenu chose \(dockChoices)")
            }
            for _ in 0 ..< 5 { await settle() }
            if !launched.isEmpty { failures.append("a Control-click or Dock menu choice opened the app: \(launched)") }
            if offMain.recorded.filter({ $0 == "read Dock menu" }).count != 2 {
                failures.append("the Dock menu was read \(offMain.recorded) instead of once per Show Dock Menu")
            }

            tracking.pick = { $0.items.first }
            guard await click("Fixture 2", down: .rightMouseDown, up: .rightMouseUp, modifiers: []),
                  await waitFor({ tracking.menus.count == 6 && launched == [apps[1].url] })
            else {
                return failures + ["right-clicking an app that isn't running didn't offer to open it: "
                    + "menus \(tracking.menus.map(describe)), launched \(launched)"]
            }
            if describe(tracking.menus[5]) != [L("開く"), L("Finderに表示")] {
                failures.append("an app that isn't running or in the Dock showed \(describe(tracking.menus[5]))")
            }

            launched.removeAll()
            guard await click("Fixture 3", down: .leftMouseDown, up: .leftMouseUp, modifiers: []),
                  await waitFor({ launched == [apps[2].url] })
            else { return failures + ["a plain click no longer opened the app: \(launched)"] }
            if tracking.menus.count != 6 { failures.append("a plain click showed a menu") }
            return failures
        }
        return failures + (await checkDockMenus())
    }

    @MainActor
    private static func checkNewTabHoverGlow() -> [String] {
        var access = WindowAccessClient()
        access.isTrusted = { true }
        access.scan = { WindowScan() }
        let page = NewTabPage(access: access, isAvailable: { _ in true }, launch: { _ in [] },
                              choose: { _ in false }, applications: {
                                  ["com.apple.finder", "com.apple.TextEdit"].compactMap { id in
                                      guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                                      else { return nil }
                                      return LauncherApplication(
                                          url: url,
                                          name: FileManager.default.displayName(atPath: url.path),
                                          lastUsed: nil
                                      )
                                  }
                              })
        let windows = (0 ..< 2).map {
            WindowCandidate(element: AXUIElementCreateApplication(pid_t(910_100 + $0)), application: .current,
                            title: "Glow \($0)")
        }
        let restore = L("%d件を復元", 0)
        return checkToolbarHover()
            + checkHoverGlow(page, size: NSSize(width: 560, height: 450),
                             items: ["Finder", "TextEdit", L("一覧を更新"), L("アプリを複数選択")])
            + checkHoverGlow(WindowChoiceGrid(windows: windows, previews: nil, restoring: []) { _ in false },
                             size: NSSize(width: 560, height: 260), items: ["Glow 0", "Glow 1", restore],
                             disabled: [restore])
    }

    @MainActor
    private static func checkToolbarHover() -> [String] {
        let frame = NSRect(x: 0, y: 0, width: 780, height: 150)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let chrome = WorkspaceChromeView(frame: frame)
        window.contentView = chrome
        chrome.setWorkspaceName("Hover workspace")
        chrome.layoutSubtreeIfNeeded()
        defer { window.close() }
        func pixels(_ button: NSButton) -> Data? {
            guard let bitmap = button.bitmapImageRepForCachingDisplay(in: button.bounds) else { return nil }
            button.cacheDisplay(in: button.bounds, to: bitmap)
            return bitmap.representation(using: .png, properties: [:])
        }
        var failures: [String] = []
        for button in [chrome.addButton, chrome.workspaceButton, chrome.columnSelector, chrome.combineButton] {
            guard let owner = button.trackingAreas.first(where: {
                $0.options.contains([.mouseEnteredAndExited, .activeAlways, .inVisibleRect])
                    && ($0.owner as? NSView)?.superview === button
            })?.owner as? NSView else { return ["no hover tracking on \(button.title)"] }
            let event = TabBarTrackingEvent()
            owner.mouseExited(with: event)
            guard let initial = pixels(button) else { return ["could not render \(button.title)"] }
            owner.mouseEntered(with: event)
            if (pixels(button) != initial) != button.isEnabled {
                failures.append("hover did not respect enabled state on \(button.title)")
            }
            owner.mouseExited(with: event)
            if pixels(button) != initial { failures.append("leaving \(button.title) did not restore its appearance") }
        }
        return failures
    }

    @MainActor
    private static func checkCloseSlotsAndWrapping() -> [String] {
        let host = WorkspaceWindow(contentRect: NSRect(x: 100, y: 100, width: 930, height: 600),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        let chrome = WorkspaceChromeView(frame: .zero)
        host.contentView = chrome
        host.orderBack(nil)
        defer { host.close() }
        // A compressed name could otherwise grow back into space freed by closed tabs and shift the next ×.
        chrome.setWorkspaceName("A workspace name long enough to be compressed")
        var failures: [String] = []
        let click = TabCloseProbe()
        let tracking = TabBarTrackingEvent()
        tracking.area = chrome.addButton.superview?.trackingAreas.first { $0.owner === chrome }
        guard tracking.area != nil else { return ["missing tab bar pointer tracking"] }
        let all = (0 ..< 27).map {
            WorkspaceTabItem(id: UUID(), title: $0.isMultiple(of: 2) ? "A" : "A longer title", selected: $0 == 0)
        }
        var items = all
        var groups: [WorkspaceChromeView.Tab] = []
        func layout() {
            chrome.layoutSubtreeIfNeeded()
            chrome.tabs.window?.contentView?.layoutSubtreeIfNeeded()
        }
        func settle() {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.24))
            layout()
        }
        func render() {
            groups = chrome.setTabs(items)
            for (index, tab) in groups.enumerated() {
                tab.select.tag = index
                tab.close.tag = index
                tab.close.target = click
                tab.close.action = #selector(TabCloseProbe.click(_:))
            }
            if let first = groups.first { chrome.revealTab(first.view) }
            layout()
        }
        click.remove = { items.remove(at: $0); render() }
        defer { click.remove = { _ in } }
        func screenPoint(_ view: NSView, x: CGFloat? = nil) -> NSPoint {
            view.window!
                .convertPoint(toScreen: view.convert(NSPoint(x: x ?? view.bounds.midX, y: view.bounds.midY), to: nil))
        }
        func closePoint(_ tab: WorkspaceChromeView.Tab) -> NSPoint {
            tab.view.mouseEntered(with: tracking)
            layout()
            return screenPoint(tab.close)
        }
        func closeTwice(at slot: Int) {
            let point = closePoint(groups[slot])
            let viewport = chrome.tabs.visibleRect
            chrome.mouseEntered(with: tracking)
            for _ in 0 ..< 2 {
                let next = groups[slot + 1].id
                groups[slot].view.mouseEntered(with: tracking)
                let hit = chrome.hitTest(host.convertPoint(fromScreen: point))
                if hit !== groups[slot].close {
                    failures.append("slot \(slot): repeated click missed × at \(point)")
                    break
                }
                (hit as? NSButton)?.performClick(nil)
                let center = closePoint(groups[slot])
                let visible = chrome.tabs.visibleRect
                if groups[slot].id != next || abs(center.x - point.x) > 1 || abs(center.y - point.y) > 1
                    || visible.origin != viewport.origin || visible.height != viewport.height {
                    failures
                        .append(
                            "slot \(slot): next × moved from \(point) to \(center), viewport \(viewport) → \(chrome.tabs.visibleRect)"
                        )
                }
            }
        }
        for (count, scroll) in [(7, false), (all.count, true)] {
            items = Array(all.prefix(count))
            render()
            settle()
            if scroll { chrome.revealTab(groups[count - 1].view) }
            let slot = scroll ? count - 4 : 2
            let width = groups[slot].view.bounds.width
            let plus = screenPoint(chrome.addButton).x
            closeTwice(at: slot)
            let pulled = plus - screenPoint(chrome.addButton).x
            if abs(pulled - 2 * (width + chrome.tabs.spacing)) > 1 {
                failures.append("slot \(slot): + moved \(pulled) pt instead of following the closed tabs")
            }
            chrome.mouseExited(with: tracking)
            layout()
            if !scroll, groups[slot].view.bounds.width <= width + 1 {
                failures.append("leaving the tab bar did not redistribute freed space")
            }
        }

        // Closing the rightmost tab resizes at once, so the new last × lands under the pointer.
        items = Array(all.prefix(7))
        render()
        settle()
        let lastClose = closePoint(groups[groups.count - 1])
        let compressedWidth = groups[0].view.bounds.width
        chrome.mouseEntered(with: tracking)
        for _ in 0 ..< 2 {
            groups.last?.view.mouseEntered(with: tracking)
            let hit = chrome.hitTest(host.convertPoint(fromScreen: lastClose))
            guard hit === groups.last?.close else {
                failures.append("closing the rightmost tab moved the next × away from \(lastClose)")
                break
            }
            (hit as? NSButton)?.performClick(nil)
        }
        if groups[0].view.bounds.width <= compressedWidth + 1 {
            failures.append("closing the rightmost tab under the pointer did not resize the remaining tabs")
        }
        chrome.mouseExited(with: tracking)

        chrome.wrapsCrowdedTabs = true
        for position: TabBarPosition in [.top, .bottom] {
            chrome.setTabBarPosition(position)
            items = all
            render()
            settle()
            guard let split = chrome.tabs.secondRow, split < groups.count else {
                failures.append("\(position): overflow did not wrap")
                continue
            }
            let second = groups[split]
            let topFrame = groups[0].view.frame, lower = second.view.frame
            if lower.maxY > topFrame.minY || lower.minX != topFrame.minX || abs(lower.width - topFrame.width) > 1
                || chrome.tabs.visibleRect.width >= chrome.tabs.bounds.width {
                failures.append("\(position): crowded rows did not align or scroll together: \(topFrame), \(lower)")
            }
            let point = screenPoint(second.view, x: 1)
            second.view.mouseEntered(with: tracking)
            if chrome.tabInsertionIndex(at: point) != split || chrome
                .hitTest(host.convertPoint(fromScreen: screenPoint(second.close))) !== second.close {
                failures.append("\(position): could not target the first tab in the second row")
            }
            chrome.showWindowDropTarget(at: point, requiresPermission: false)
            if let preview = chrome.windowDropPreview as? WorkspaceTabGroup,
               chrome.tabs.arrangedSubviews.firstIndex(of: preview) == split,
               let title = preview.arrangedSubviews.first as? NSButton, title.alignment == .left {
                if abs(preview.frame.width - second.view.frame.width) >
                    1 { failures.append("drop preview width differs") }
            } else { failures.append("\(position): window preview did not follow the target row") }
            chrome.hideWindowDropTarget()
            layout()
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.setString("across-rows", forType: workspaceTabDragType)
            let source = groups[0].select, destination = screenPoint(groups[split + 1].select)
            var reordered: [Int]?
            chrome.onReorderTabs = { reordered = $0 }
            chrome.beginTabDrag(source: source, token: "across-rows")
            if !chrome.performTabReorder(pasteboard: board, source: source, screenPoint: destination)
                || reordered?[split + 1] != 0 { failures.append("\(position): drag failed to reorder across rows") }
            chrome.setAutoHideTabBar(true)
            chrome.setAutoHiddenToolbarVisible(true)
            layout()
            if (chrome.autoHiddenToolbarPanel?.frame.height ?? 0) < chrome.tabs.bounds.height {
                failures.append("\(position): auto-hidden bar clipped its second row")
            }
            chrome.setAutoHideTabBar(false)
            chrome.mouseExited(with: tracking)
            let capacity =
                Int((chrome.tabs.visibleRect.width + chrome.tabs.spacing) / (topFrame.width + chrome.tabs.spacing))
            items = Array(all.prefix(capacity + 2))
            render()
            settle()
            guard let boundary = chrome.tabs.secondRow, boundary >= 1, boundary + 1 < groups.count else {
                failures.append("\(position): second row was not available for repeated closes")
                continue
            }
            closeTwice(at: boundary - 1)
            if chrome.tabs.secondRow != boundary { failures.append("\(position): row collapsed under the pointer") }
            chrome.mouseExited(with: tracking)
            settle()
            if chrome.tabs.secondRow != nil || chrome.tabs.visibleRect.height >= 64 {
                failures
                    .append(
                        "\(position): wrapping did not collapse: split=\(String(describing: chrome.tabs.secondRow)), strip=\(chrome.tabs.bounds), visible=\(chrome.tabs.visibleRect), widths=\(groups.map { $0.view.frame.width })"
                    )
            }
        }
        // A warning beside a full row squeezes its tabs: a second row would make the bar taller and resize the panes.
        chrome.setTabBarPosition(.top)
        var fullRow = 0
        for count in 1 ... all.count {
            items = Array(all.prefix(count))
            render()
            settle()
            if chrome.tabs.secondRow != nil { break }
            fullRow = count
        }
        items = Array(all.prefix(fullRow))
        render()
        settle()
        let panes = chrome.stage.frame
        chrome.showNotice(.attention("Fixture warning"))
        settle()
        if fullRow == 0 || chrome.tabs.secondRow != nil || chrome.stage.frame != panes || chrome.noticeMark.isHidden {
            failures.append(
                "a warning beside \(fullRow) tabs opened a second row or resized the panes: \(chrome.stage.frame) from \(panes)"
            )
        }
        chrome.showNotice(.information("Fixture hint"))
        settle()
        if chrome.tabs.secondRow != nil || chrome.stage.frame != panes || !chrome.noticeMark.isHidden {
            failures.append("clearing a warning beside a full row changed the tab rows or panes")
        }
        items = all
        for i in 0 ..< 2 {
            items[i].applicationID = "grouped"
            items[i].hasManagedWindow = true
        }
        chrome.groupsTabsByApp = true
        render()
        settle()
        let visible = groups.filter { !$0.view.isHidden }
        if let split = chrome.tabs.secondRow, visible.indices.contains(split) {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.setString("wrapped-icon", forType: workspaceTabDragType)
            let source = groups[0].select, point = screenPoint(visible[split].view)
            var reordered: [Int]?
            chrome.onReorderTabs = { reordered = $0 }
            chrome.beginTabDrag(source: source, token: "wrapped-icon")
            if !chrome.performTabReorder(pasteboard: board, source: source, screenPoint: point)
                || reordered?.firstIndex(of: 0) != split || reordered?.firstIndex(of: 1) != split + 1 {
                failures.append("a hidden app tab shifted its icon's drop slot in the second row")
            }
        } else { failures.append("the grouped reorder fixture did not wrap") }
        chrome.groupsTabsByApp = false
        chrome.setTabBarPosition(.left)
        chrome.setVerticalTabBarWidth(236)
        items = Array(all.prefix(2))
        items[0].tabPinned = true
        render()
        settle()
        let normal = groups[1]
        let frames = groups.map(\.view.frame)
        let normalClosePoint = closePoint(normal)
        normal.view.mouseExited(with: tracking)
        func hitsClose() -> Bool { chrome.hitTest(host.convertPoint(fromScreen: normalClosePoint)) === normal.close }
        if normal.close.alphaValue != 0 || hitsClose() {
            failures.append("a tab not under the pointer showed or accepted a click on ×")
        }
        normal.view.mouseEntered(with: tracking)
        chrome.updateTabs(items)
        layout()
        if normal.close.alphaValue != 1 || normal.close.isHidden || !hitsClose() || groups.map(\.view.frame) != frames {
            failures.append("hover did not reveal a clickable × in place on the unpinned tab")
        }
        normal.view.mouseExited(with: tracking)
        groups[0].view.mouseEntered(with: tracking)
        if normal.close.alphaValue != 0 || hitsClose() || !groups[0].close.isHidden {
            failures.append("moving to a pinned tab left a × visible or clickable")
        }
        chrome.setTabBarPosition(.top)
        items = all
        render()
        settle()
        chrome.showWindowDropTarget(at: screenPoint(groups[0].view), requiresPermission: false)
        if let preview = chrome.windowDropPreview as? WorkspaceTabGroup {
            if preview.arrangedSubviews.count != 1 || abs(preview.frame.width - groups[1].view.frame.width) > 1 {
                failures.append("the drop preview showed × or differed from the width of a tab")
            }
        } else { failures.append("missing window drop preview") }
        chrome.hideWindowDropTarget()
        items = Array(all.prefix(3))
        items[2].tabPinned = true
        func isClickable(_ tab: WorkspaceChromeView.Tab) -> Bool {
            guard !tab.close.isHidden else { return false }
            let point = chrome.convert(NSPoint(x: tab.close.bounds.midX, y: tab.close.bounds.midY), from: tab.close)
            return chrome.hitTest(point) === tab.close
        }
        for position: TabBarPosition in [.top, .left] {
            chrome.setTabBarPosition(position)
            items[0].selected = true
            items[1].selected = false
            items[2].selected = false
            render()
            groups.forEach { $0.view.clearHover() }
            layout()
            let frames = groups.map(\.view.frame)
            let fullWidth = groups[0].select.frame.width
            if groups.contains(where: { $0.close.alphaValue != 0 }) {
                failures.append("\(position): hover mode showed × without hovering")
            }
            chrome.showsCloseButtonOnActiveTab = true
            groups[1].view.mouseEntered(with: tracking)
            layout()
            if !isClickable(groups[0]) || groups[1].close.alphaValue != 0 || !groups[2].close.isHidden
                || groups[0].select.frame.width >= fullWidth || groups.map(\.view.frame) != frames {
                failures.append("\(position): active-tab mode did not reserve × space only on the selected tab")
            }
            items[0].selected = false
            items[1].selected = true
            chrome.updateTabs(items)
            groups[1].view.clearHover()
            layout()
            if groups[0].close.alphaValue != 0 || !isClickable(groups[1])
                || groups[0].select.frame.width != fullWidth || groups.map(\.view.frame) != frames {
                failures.append("\(position): changing selection did not move × and return its space to the old title")
            }
            items[1].selected = false
            items[2].selected = true
            chrome.updateTabs(items)
            groups[0].view.mouseEntered(with: tracking)
            groups[2].view.mouseEntered(with: tracking)
            layout()
            if groups.contains(where: { $0.close.alphaValue != 0 }) || !groups[2].close.isHidden {
                failures.append("\(position): hovering or selecting a pinned tab revealed × in active-tab mode")
            }
            chrome.showsCloseButtonOnActiveTab = false
            if !isClickable(groups[0]) || !groups[2].close.isHidden || groups.map(\.view.frame) != frames {
                failures.append("\(position): disabling active-tab mode did not immediately restore hover behavior")
            }
            groups.forEach { $0.view.clearHover() }
        }
        return failures
    }

    /// Icon-only tabs hide window names but keep them for help and accessibility, and stay narrow in a wide bar.
    @MainActor
    private static func checkIconOnlyTabs() -> [String] {
        let host = WorkspaceWindow(contentRect: NSRect(x: 100, y: 100, width: 930, height: 600),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        let chrome = WorkspaceChromeView(frame: .zero)
        host.contentView = chrome
        host.orderBack(nil)
        defer { host.close() }
        func layout() {
            chrome.layoutSubtreeIfNeeded()
            chrome.tabs.window?.contentView?.layoutSubtreeIfNeeded()
        }
        let icon = NSWorkspace.shared.icon(forFile: "/System/Applications/TextEdit.app")
        var items = [
            WorkspaceTabItem(id: UUID(), title: "Quarterly report draft", icon: icon, selected: true),
            WorkspaceTabItem(id: UUID(), title: "Meeting notes", icon: icon, selected: false),
            WorkspaceTabItem(id: UUID(), title: "New Tab", selected: false),
        ]
        var tabs = chrome.setTabs(items)
        layout()
        let titledWidth = tabs[0].view.frame.width
        var failures: [String] = []
        chrome.showsTabIconsOnly = true
        layout()
        for (tab, item) in zip(tabs, items) {
            if !tab.select.title.isEmpty || tab.select.image == nil || tab.select.imagePosition != .imageOnly {
                failures.append("icon-only tab ‘\(item.title)’ still showed its title or lost its icon")
            }
            if tab.select.accessibilityLabel() != item.title || tab.select.accessibilityHelp() != item.title {
                failures.append("icon-only tab ‘\(item.title)’ lost its name for help or accessibility")
            }
            let width = tab.view.frame.width
            if width > WindowGeometry.iconOnlyTabContentWidth + 34 + 1 || width >= titledWidth {
                failures.append("icon-only tab ‘\(item.title)’ was \(width) wide (titled \(titledWidth))")
            }
        }
        items[1] = WorkspaceTabItem(id: items[1].id, title: "Renamed notes", icon: icon, selected: false)
        items[0].shortcutNumber = 1
        items[2].shortcutNumber = 9
        chrome.updateTabs(items)
        if !tabs[1].select.title.isEmpty || tabs[1].select.accessibilityLabel() != "Renamed notes" {
            failures.append("updating an icon-only tab showed its title or kept its old name")
        }
        if tabs[0].select.shortcutNumberBadge?.number != 1
            || tabs[2].select.shortcutNumberBadge?.number != 9
            || (tabs[0].select.cell as? WorkspaceTabButtonCell)?.trailingInset == 0
        {
            failures.append("Control+Shift shortcut numbers were not shown on their tabs")
        }
        items[0].shortcutNumber = nil
        chrome.updateTabs(items)
        if tabs[0].select.shortcutNumberBadge?.isHidden != true {
            failures.append("shortcut number stayed visible after the modifier hint was dismissed")
        }
        chrome.setTabBarPosition(.left)
        layout()
        if !tabs[0].select.title.isEmpty || tabs[0].select.imagePosition != .imageLeading {
            failures.append("icon-only tabs in a vertical bar showed titles or moved their icons off the leading edge")
        }
        chrome.setTabBarPosition(.top)
        chrome.showsTabIconsOnly = false
        tabs = chrome.setTabs(items)
        layout()
        if tabs[0].select.title != items[0].title || tabs[2].select.image != nil
            || abs(tabs[0].view.frame.width - titledWidth) > 1 {
            failures.append("turning icon-only tabs off did not restore titles and widths")
        }
        return failures
    }

    /// The compact tab bar trims the tabs and hides the workspace name; its other controls wait behind a handle at
    /// the end of the bar and cover the tabs only while the handle or they are hovered.
    @MainActor
    private static func checkCompactTabBar() -> [String] {
        let host = WorkspaceWindow(contentRect: NSRect(x: 100, y: 100, width: 930, height: 600),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        let chrome = WorkspaceChromeView(frame: .zero)
        host.contentView = chrome
        chrome.setWorkspaceName("Workspace")
        host.orderBack(nil)
        defer {
            chrome.compactTabBar = false
            chrome.setAutoHideTabBar(false)
            host.close()
        }
        func layout() {
            chrome.layoutSubtreeIfNeeded()
            chrome.tabs.window?.contentView?.layoutSubtreeIfNeeded()
        }
        func center(_ view: NSView) -> NSPoint {
            let frame = view.window!.convertToScreen(view.convert(view.bounds, to: nil))
            return NSPoint(x: frame.midX, y: frame.midY)
        }
        let items = (0 ..< 12).map {
            WorkspaceTabItem(id: UUID(), title: "Document \($0) with a long title", selected: $0 == 0)
        }
        let tabs = chrome.setTabs(items)
        layout()
        let regularTab = tabs[0].view.frame
        let regularPadding = regularTab.width - tabs[0].select.frame.width
        let regularViewport = chrome.tabs.visibleRect.width
        var failures: [String] = []

        chrome.compactTabBar = true
        layout()
        let tucked: [NSView] = [
            chrome.workspaceButton, chrome.workspaceMenuButton, chrome.combineButton, chrome.columnSelector,
            chrome.rowSelector, chrome.permissionButton,
        ]
        if tucked.contains(where: { !$0.isHiddenOrHasHiddenAncestor }) {
            failures.append("compact tab bar still showed the workspace name or the controls after the tabs")
        }
        if chrome.addButton.isHiddenOrHasHiddenAncestor { failures.append("compact tab bar hid the + button") }
        let compactTab = tabs[0].view.frame
        let compactPadding = compactTab.width - tabs[0].select.frame.width
        if compactTab.height >= regularTab.height || compactPadding >= regularPadding {
            failures.append(
                "compact tabs kept their size: height \(compactTab.height) (was \(regularTab.height)), padding \(compactPadding) (was \(regularPadding))"
            )
        }
        if chrome.tabs.visibleRect.width <= regularViewport + 100 {
            failures.append(
                "compact tab bar did not give the tabs the name's and controls' room: \(chrome.tabs.visibleRect.width) (was \(regularViewport))"
            )
        }
        guard let handle = chrome.compactControlsHandleScreenFrame else {
            return failures + ["compact tab bar had no handle for its controls"]
        }
        if handle.maxX < host.frame.maxX - 8 {
            failures.append("compact tab bar handle was not at the end of the bar: \(handle) in \(host.frame)")
        }
        let tabFrames = tabs.map(\.view.frame)
        chrome.updateCompactControlsHover(at: NSPoint(x: handle.midX, y: handle.midY))
        layout()
        if !chrome.compactControlsRevealed || chrome.columnSelector.isHiddenOrHasHiddenAncestor
            || chrome.workspaceMenuButton.isHiddenOrHasHiddenAncestor {
            failures.append("hovering the compact tab bar handle did not show its controls")
        }
        if let tray = chrome.compactControlsScreenFrame {
            if tray.maxX > handle.minX || !host.frame.contains(tray) {
                failures.append("compact tab bar controls were not beside the handle: \(tray), handle \(handle)")
            }
        } else {
            failures.append("compact tab bar controls had no frame after hovering the handle")
        }
        if tabs.map(\.view.frame) != tabFrames {
            failures.append("showing the compact tab bar controls moved the tabs")
        }
        let selectorPoint = chrome.convert(
            chrome.convert(chrome.columnSelector.bounds, from: chrome.columnSelector), to: chrome.superview
        )
        if let hit = chrome.hitTest(NSPoint(x: selectorPoint.midX, y: selectorPoint.midY)),
           hit === chrome.columnSelector || hit.isDescendant(of: chrome.columnSelector) {
        } else {
            failures.append("the shown compact tab bar controls did not receive clicks above the tabs")
        }
        let start = Date()
        chrome.updateCompactControlsHover(
            at: center(chrome.columnSelector),
            now: start.addingTimeInterval(WorkspaceChromeView.compactControlsHideDelay * 2)
        )
        let away = NSPoint(x: host.frame.minX + 20, y: host.frame.minY + 20)
        chrome.updateCompactControlsHover(at: away, now: start)
        if !chrome.compactControlsRevealed {
            failures.append("compact tab bar controls hid while the pointer was on them or right after it left")
        }
        chrome.updateCompactControlsHover(
            at: away, now: start.addingTimeInterval(WorkspaceChromeView.compactControlsHideDelay + 0.05)
        )
        if chrome.compactControlsRevealed || !chrome.columnSelector.isHiddenOrHasHiddenAncestor {
            failures.append("compact tab bar controls stayed after the pointer left them")
        }

        chrome.setAutoHideTabBar(true)
        chrome.setAutoHiddenToolbarVisible(true)
        layout()
        if let panel = chrome.autoHiddenToolbarPanel, let panelHandle = chrome.compactControlsHandleScreenFrame {
            if !panel.frame.insetBy(dx: -1, dy: -1).contains(panelHandle) {
                failures.append("auto-hidden compact tab bar put its handle outside the bar")
            }
            chrome.updateCompactControlsHover(at: NSPoint(x: panelHandle.midX, y: panelHandle.midY))
            if !chrome.compactControlsRevealed {
                failures.append("hovering the auto-hidden compact tab bar handle did not show its controls")
            }
            chrome.setAutoHiddenToolbarVisible(false)
            if chrome.compactControlsRevealed {
                failures.append("hiding the auto-hidden compact tab bar left its controls shown")
            }
        } else {
            failures.append("auto-hidden compact tab bar had no handle")
        }
        chrome.setAutoHideTabBar(false)

        chrome.setTabBarPosition(.left)
        layout()
        if let verticalHandle = chrome.compactControlsHandleScreenFrame {
            chrome.updateCompactControlsHover(at: NSPoint(x: verticalHandle.midX, y: verticalHandle.midY))
            layout()
            if let tray = chrome.compactControlsScreenFrame, tray.minY >= verticalHandle.maxY,
               host.frame.contains(tray) {
            } else {
                failures.append("vertical compact tab bar did not show its controls above the handle")
            }
            chrome.updateCompactControlsHover(at: away, now: Date().addingTimeInterval(-1))
            chrome.updateCompactControlsHover(at: away)
        } else {
            failures.append("vertical compact tab bar had no handle")
        }
        chrome.setTabBarPosition(.top)

        chrome.compactTabBar = false
        layout()
        if tucked.dropFirst(2)
            .contains(where: { $0.isHiddenOrHasHiddenAncestor || $0.superview !== chrome.addButton.superview })
            || chrome.workspaceButton.isHiddenOrHasHiddenAncestor || chrome.workspaceMenuButton.window != nil
            || chrome.compactControlsHandleScreenFrame != nil {
            failures.append("turning the compact tab bar off did not put the name and controls back in the bar")
        }
        if abs(tabs[0].view.frame.height - regularTab.height) > 0.5
            || abs(tabs[0].view.frame.width - tabs[0].select.frame.width - regularPadding) > 0.5
            || abs(chrome.tabs.visibleRect.width - regularViewport) > 1 {
            failures.append(
                "turning the compact tab bar off did not restore the tabs: \(tabs[0].view.frame), viewport \(chrome.tabs.visibleRect.width) (was \(regularTab), \(regularViewport))"
            )
        }
        return failures
    }

    /// An auto-hidden tab bar draws its tabs like the regular bar, not grayed out.
    @MainActor
    private static func checkAutoHiddenTabAppearance() -> [String] {
        let host = WorkspaceWindow(contentRect: NSRect(x: 100, y: 100, width: 930, height: 600),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        let chrome = WorkspaceChromeView(frame: .zero)
        host.contentView = chrome
        host.orderBack(nil)
        defer {
            chrome.setAutoHideTabBar(false)
            host.close()
        }
        let tabs = chrome.setTabs([
            WorkspaceTabItem(id: UUID(), title: "Selected document", selected: true),
            WorkspaceTabItem(id: UUID(), title: "Other document", selected: false),
        ])
        let tab = tabs[1]
        // The unselected tab's translucent background and its title's contrast against it.
        func sample(in root: NSView) -> (background: NSColor, contrast: CGFloat)? {
            root.layoutSubtreeIfNeeded()
            root.window?.displayIfNeeded()
            guard let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return nil }
            root.cacheDisplay(in: root.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / root.bounds.width
            func color(_ point: NSPoint) -> NSColor? {
                let y = root.isFlipped ? point.y : root.bounds.height - point.y
                return bitmap.colorAt(x: Int(point.x * scale), y: Int(y * scale))?.usingColorSpace(.deviceRGB)
            }
            func luminance(_ color: NSColor) -> CGFloat {
                0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
            }
            let group = tab.view.convert(tab.view.bounds, to: root)
            guard let background = color(NSPoint(x: group.minX + 3, y: group.midY)) else { return nil }
            let title = tab.select.convert(tab.select.bounds, to: root).insetBy(dx: 2, dy: 4)
            var contrast: CGFloat = 0
            for y in stride(from: title.minY, to: title.maxY, by: 0.5) {
                for x in stride(from: title.minX, to: min(title.maxX, title.minX + 80), by: 0.5) {
                    if let pixel = color(NSPoint(x: x, y: y)) {
                        contrast = max(contrast, abs(luminance(pixel) - luminance(background)))
                    }
                }
            }
            return (background, contrast)
        }
        guard let regular = sample(in: chrome) else { return ["couldn't render the regular tab bar"] }
        chrome.setAutoHideTabBar(true)
        chrome.setAutoHiddenToolbarVisible(true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        guard let panel = chrome.autoHiddenToolbarPanel?.contentView, let hidden = sample(in: panel) else {
            return ["couldn't render the auto-hidden tab bar"]
        }
        let difference = abs(regular.background.redComponent - hidden.background.redComponent)
            + abs(regular.background.greenComponent - hidden.background.greenComponent)
            + abs(regular.background.blueComponent - hidden.background.blueComponent)
        if difference > 0.1 || hidden.contrast < regular.contrast * 0.8 {
            return ["auto-hidden tabs looked grayed out: background \(hidden.background) vs \(regular.background), "
                + "title contrast \(hidden.contrast) vs \(regular.contrast)"]
        }
        return []
    }

    @MainActor
    private static func checkTabBarHideDelay(_ controller: WorkspaceController, edge: NSPoint, outside: NSPoint)
        -> [String]
    {
        let suite = "WindowDockTabBarHideDelaySmoke-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return ["could not create isolated settings"] }
        let settings = TabBarHideDelaySettings(defaults: defaults)
        let revealSettings = TabBarRevealDelaySettings(defaults: defaults)
        controller.setAutoHideTabs(true)
        defer {
            controller.setAutoHideTabs(false)
            controller.tabBarHideDelay = nil
            controller.setAutoHiddenTabBarRevealDelay(TabBarRevealDelaySettings.defaultDelay)
            defaults.removePersistentDomain(forName: suite)
        }

        func edit(_ entries: [String]) -> Bool {
            var remaining = entries[...]
            let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
                MainActor.assumeIsolated {
                    guard let window = NSApp.modalWindow else { return }
                    guard let field = window.initialFirstResponder as? NSTextField, let text = remaining.popFirst()
                    else { NSApp.abortModal(); return }
                    field.stringValue = text
                    NSApp.stopModal(withCode: .alertFirstButtonReturn)
                }
            }
            RunLoop.main.add(timer, forMode: .modalPanel)
            defer { timer.invalidate() }
            return settings.edit() && remaining.isEmpty
        }

        var failures: [String] = []
        if revealSettings.seconds != TabBarRevealDelaySettings.defaultDelay {
            failures.append("auto-hidden tab bar reveal delay did not use the 80 ms default")
        }
        defaults.set(0.5, forKey: "autoHiddenTabBarRevealDelay")
        controller.setAutoHiddenTabBarRevealDelay(revealSettings.seconds)
        var revealStart = ProcessInfo.processInfo.systemUptime + 10
        controller.updateAutoHiddenTabBar(at: outside, now: revealStart - 1)
        controller.updateAutoHiddenTabBar(at: edge, now: revealStart)
        controller.updateAutoHiddenTabBar(at: edge, now: revealStart + 0.49)
        if controller.isAutoHiddenToolbarVisible {
            failures.append("auto-hidden tab bar appeared before its configured reveal delay")
        }
        controller.updateAutoHiddenTabBar(at: edge, now: revealStart + 0.5)
        if !controller.isAutoHiddenToolbarVisible {
            failures.append("auto-hidden tab bar did not appear at its configured reveal delay")
        }
        if let chrome = controller.window.contentView as? WorkspaceChromeView {
            chrome.groupsTabsByApp = true
            let item = WorkspaceTabItem(id: UUID(), title: "Chooser on auto-hidden bar", selected: true,
                                        hasManagedWindow: true, applicationID: "app.one")
            let tabs = chrome.setTabs([item])
            chrome.autoHiddenToolbarPanel?.contentView?.layoutSubtreeIfNeeded()
            tabs[0].view.mouseEntered(with: TabBarTrackingEvent())
            controller.updateAutoHiddenTabBar(at: outside, now: revealStart + 5)
            if !controller.isAutoHiddenToolbarVisible || !chrome.isAppTabChooserShown {
                failures.append("the auto-hidden tab bar closed under the open app window chooser")
            }
            chrome.clearTabs()
            chrome.groupsTabsByApp = false
        }
        defaults.set(3.01, forKey: "autoHiddenTabBarRevealDelay")
        if revealSettings.seconds != TabBarRevealDelaySettings.defaultDelay {
            failures.append("auto-hidden tab bar reveal delay did not reject values above three seconds")
        }
        controller.setAutoHiddenTabBarRevealDelay(TabBarRevealDelaySettings.defaultDelay)
        revealStart += 10
        controller.updateAutoHiddenTabBar(at: outside, now: revealStart)

        func checkTimeout(from start: TimeInterval, delay: TimeInterval, reason: String) {
            if delay > 0 { controller.updateAutoHiddenTabBar(at: outside, now: start + delay - 0.01) }
            if !controller.isAutoHiddenToolbarVisible { failures.append("\(reason): hid before \(delay) s") }
            controller.updateAutoHiddenTabBar(at: outside, now: start + delay + 0.01)
            if controller.isAutoHiddenToolbarVisible { failures.append("\(reason): still visible after \(delay) s") }
        }
        var start = revealStart + 10
        func checkDelays(pointer: TimeInterval, temporary: TimeInterval) {
            controller.tabBarHideDelay = TabBarHideDelaySettings(defaults: defaults).seconds
            controller.updateAutoHiddenTabBar(at: edge, now: start)
            controller.updateAutoHiddenTabBar(at: edge, now: start + 0.1)
            checkTimeout(from: start + 0.1, delay: pointer, reason: "pointer left tab bar")
            start += 10
            controller.revealAutoHiddenTabBarTemporarily(now: start)
            checkTimeout(from: start, delay: temporary, reason: "temporarily revealed tab bar")
            start += 10
        }
        checkDelays(pointer: 0.8, temporary: 1.5)
        for delay in [0, 0.25, 2.75] {
            let entries = delay == 0 ? ["-1", "2x", "0"] : [delay.formatted()]
            guard edit(entries) else { return failures + ["could not edit the tab bar hide delay"] }
            checkDelays(pointer: delay, temporary: delay)
        }
        guard edit([""]) else { return failures + ["could not reset the tab bar hide delay"] }
        checkDelays(pointer: 0.8, temporary: 1.5)
        return failures
    }

    /// The tab bar opacity setting lists opaque and lower levels, checks the chosen one, remembers it, and reports each
    /// choice; an unknown stored value falls back to opaque.
    @MainActor
    private static func checkTabBarOpacitySettings() -> [String] {
        let suite = "WindowDockTabBarOpacitySmoke-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return ["could not create isolated settings"] }
        defer { defaults.removePersistentDomain(forName: suite) }
        var failures: [String] = []
        let settings = TabBarOpacitySettings(defaults: defaults)
        var reported: [CGFloat] = []
        settings.onChange = { reported.append($0) }
        let levels = TabBarOpacitySettings.levels
        if levels.count < 3 || levels.first != 1 || levels != levels.sorted(by: >) || Set(levels).count != levels.count
            || levels.contains(where: { $0 <= 0 })
        {
            failures.append("the tab bar opacity levels were not opaque followed by lower ones: \(levels)")
        }
        if settings.opacity != 1 { failures.append("the tab bar was not opaque by default: \(settings.opacity)") }
        let menu = settings.menu()
        let titles = menu.items.map(\.title)
        if titles.count != levels.count || titles.first != L("不透明") || Set(titles).count != titles.count
            || menu.items.map(\.state) != levels.map({ $0 == 1 ? NSControl.StateValue.on : .off })
        {
            failures.append("the tab bar opacity menu did not list every level with opaque checked: \(titles)")
        }
        for (index, level) in levels.enumerated().reversed() where menu.items.indices.contains(index) {
            let item = menu.items[index]
            if let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
            let states = settings.menu().items.map(\.state)
            if TabBarOpacitySettings(defaults: defaults).opacity != level || reported.last != level
                || states != states.indices.map({ $0 == index ? NSControl.StateValue.on : .off })
            {
                failures.append("the tab bar opacity \(titles[index]) was not remembered, checked, or reported")
            }
        }
        defaults.set(55, forKey: "tabBarOpacity")
        if TabBarOpacitySettings(defaults: defaults).opacity != 1 {
            failures.append("an unknown stored tab bar opacity did not fall back to opaque")
        }
        return failures
    }

    /// Below opaque, the tab bar blurs what is behind the workspace beneath its tabs, embedded or auto-hidden, while
    /// the panes stay opaque and the bar still takes its clicks. Each lower level covers the blur with less of the
    /// bar's color or fades the blur itself.
    @MainActor
    private static func checkTabBarOpacity() -> [String] {
        let host = WorkspaceWindow(contentRect: NSRect(x: 100, y: 100, width: 930, height: 600),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        let chrome = WorkspaceChromeView(frame: .zero)
        host.contentView = chrome
        host.orderBack(nil)
        defer {
            chrome.tabBarOpacity = 1
            chrome.setAutoHideTabBar(false)
            chrome.setTabBarPosition(.top)
            host.close()
        }
        _ = chrome.setTabs([
            WorkspaceTabItem(id: UUID(), title: "Selected document", selected: true),
            WorkspaceTabItem(id: UUID(), title: "Other document", selected: false),
        ])
        let bar = chrome.addButton.superview!
        func settle() {
            chrome.layoutSubtreeIfNeeded()
            bar.window?.contentView?.layoutSubtreeIfNeeded()
            bar.window?.displayIfNeeded()
            CATransaction.flush()
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        /// The visible material that blurs what is behind the window under the whole bar.
        func material() -> NSVisualEffectView? {
            guard let root = bar.window?.contentView else { return nil }
            let frame = bar.convert(bar.bounds, to: nil)
            var views = [root]
            while let view = views.popLast() {
                if let effect = view as? NSVisualEffectView, !effect.isHiddenOrHasHiddenAncestor,
                   effect.blendingMode == .behindWindow, effect.state == .active,
                   effect.convert(effect.bounds, to: nil).insetBy(dx: -0.5, dy: -0.5).contains(frame) {
                    return effect
                }
                views += view.subviews
            }
            return nil
        }
        /// The opacity of what the view itself paints, without its subviews.
        func ownAlpha(of view: NSView, at point: NSPoint) -> CGFloat {
            let size = view.bounds.size
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                bitsPerPixel: 0
            )
            guard let bitmap, let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return .nan }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            view.draw(view.bounds)
            NSGraphicsContext.restoreGraphicsState()
            let y = view.isFlipped ? point.y : size.height - point.y
            let drawn = bitmap.colorAt(x: Int(point.x), y: Int(y))?.alphaComponent ?? .nan
            let filled = view.layer?.backgroundColor?.alpha ?? 0
            return 1 - (1 - drawn) * (1 - filled)
        }
        /// The opacity the view and its ancestors apply to what the view shows.
        func appliedAlpha(_ view: NSView) -> CGFloat {
            sequence(first: view, next: \.superview).reduce(1) { $0 * $1.alphaValue }
        }
        /// How much the views in front of the material, other than the tabs, cover it in the middle of the bar.
        func cover(over material: NSView) -> CGFloat {
            guard let root = bar.window?.contentView else { return .nan }
            let frame = bar.convert(bar.bounds, to: nil)
            var order: [NSView] = []
            var pending = [root]
            while let view = pending.popLast() {
                order.append(view)
                pending += view.subviews.reversed()
            }
            guard let start = order.firstIndex(of: material) else { return .nan }
            var uncovered: CGFloat = 1
            for view in order[(start + 1)...] where !view.isHiddenOrHasHiddenAncestor
                && !view.isDescendant(of: material) && !view.isDescendant(of: bar) && !bar.isDescendant(of: view)
                && view.convert(view.bounds, to: nil).insetBy(dx: -0.5, dy: -0.5).contains(frame)
            {
                let point = view.convert(NSPoint(x: frame.midX, y: frame.midY), from: nil)
                uncovered *= 1 - ownAlpha(of: view, at: point) * appliedAlpha(view)
            }
            return 1 - uncovered
        }
        func center(_ rect: NSRect) -> NSPoint { NSPoint(x: rect.midX, y: rect.midY) }
        struct Look: CustomStringConvertible {
            var blur: CGFloat
            var cover: CGFloat
            var description: String { String(format: "blur %.2f, cover %.2f", blur, cover) }
        }
        var failures: [String] = []
        /// How the bar looks at `opacity`, where `background` paints the opaque bar at `point`.
        func measure(_ label: String, opacity: CGFloat, background: NSView, at point: NSPoint) -> Look? {
            chrome.tabBarOpacity = opacity
            settle()
            let painted = ownAlpha(of: background, at: point)
            guard opacity < 1 else {
                if material() != nil || painted < 0.99 {
                    failures.append("\(label): the opaque tab bar was see-through")
                }
                return nil
            }
            guard let material = material() else {
                failures.append("\(label): the tab bar at \(opacity) did not blur what is behind the workspace")
                return nil
            }
            if bar.isDescendant(of: material) {
                failures.append("\(label): the tabs at \(opacity) were inside the material, which grays them out")
            }
            if painted > 0.01 {
                failures.append("\(label): the tab bar at \(opacity) still painted an opaque background")
            }
            return Look(blur: appliedAlpha(material), cover: cover(over: material))
        }
        /// Each higher level hides more of what is behind the bar, while none below opaque hides it all.
        func checkLevels(_ label: String, _ looks: [(opacity: CGFloat, look: Look)]) {
            for (low, high) in zip(looks, looks.dropFirst()) {
                let (a, b) = (low.look, high.look)
                if !(b.blur >= a.blur - 0.01 && b.cover >= a.cover - 0.01
                    && (b.blur > a.blur + 0.01 || b.cover > a.cover + 0.01))
                {
                    failures.append("\(label): \(high.opacity) (\(b)) was not more opaque than \(low.opacity) (\(a))")
                }
            }
            if let lowest = looks.first, !(lowest.look.blur > 0.01) {
                failures.append("\(label): the tab bar at \(lowest.opacity) no longer blurred: \(lowest.look)")
            }
            if let highest = looks.last, !(highest.look.cover < 0.99) {
                failures.append("\(label): the tab bar at \(highest.opacity) hid the blur entirely: \(highest.look)")
            }
        }

        let levels = TabBarOpacitySettings.levels.sorted()
        let barCenter = center(chrome.convert(bar.bounds, from: bar))
        let stageCenter = center(chrome.convert(chrome.stage.bounds, from: chrome.stage))
        var embedded: [(opacity: CGFloat, look: Look)] = []
        for opacity in levels {
            if let look = measure("embedded", opacity: opacity, background: chrome, at: barCenter) {
                embedded.append((opacity, look))
            }
            if ownAlpha(of: chrome, at: stageCenter) < 0.99 {
                failures.append("the tab bar at \(opacity) made the panes translucent too")
            }
        }
        checkLevels("embedded", embedded)

        // On the right, the bar covers the workspace's resize grip in the bottom-right corner.
        chrome.setTabBarPosition(.right)
        for opacity in levels {
            chrome.tabBarOpacity = opacity
            settle()
            if opacity < 1, material() == nil { failures.append("the tab bar at \(opacity) on the right was opaque") }
            guard let bitmap = chrome.bitmapImageRepForCachingDisplay(in: chrome.bounds) else { continue }
            chrome.cacheDisplay(in: chrome.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / chrome.bounds.width
            func luminance(_ point: NSPoint) -> CGFloat {
                let pixel = bitmap.colorAt(x: Int(point.x * scale), y: Int((chrome.bounds.height - point.y) * scale))
                guard let color = pixel?.usingColorSpace(.deviceRGB) else { return .nan }
                return 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
            }
            let corner = NSPoint(x: chrome.bounds.maxX, y: chrome.bounds.minY)
            let beside = luminance(NSPoint(x: corner.x - 16, y: corner.y + 16))
            let line = [3.0, 4.5, 6].map { luminance(NSPoint(x: corner.x - 12 + $0, y: corner.y + 3 + $0)) }
            if !line.contains(where: { abs($0 - beside) > 0.1 }) {
                failures.append("the tab bar at \(opacity) hid the resize grip: grip \(line), bar \(beside)")
            }
        }
        chrome.setTabBarPosition(.top)

        chrome.setAutoHideTabBar(true)
        chrome.setAutoHiddenToolbarVisible(true)
        settle()
        if let panel = chrome.autoHiddenToolbarPanel, let content = panel.contentView {
            let addButton = chrome.addButton
            let add = addButton.window!.convertToScreen(addButton.convert(addButton.bounds, to: nil))
            let empty = NSPoint(x: add.maxX + 10, y: add.midY)
            let middle = center(content.bounds)
            var hidden: [(opacity: CGFloat, look: Look)] = []
            for opacity in levels {
                if let look = measure("auto-hidden", opacity: opacity, background: content, at: middle) {
                    hidden.append((opacity, look))
                }
                if ownAlpha(of: chrome, at: NSPoint(x: chrome.bounds.midX, y: chrome.bounds.maxY - 12)) < 0.99 {
                    failures.append("auto-hiding the tab bar at \(opacity) left a see-through strip in the workspace")
                }
                if NSWindow.windowNumber(at: empty, belowWindowWithWindowNumber: 0) != panel.windowNumber {
                    failures.append("clicks on an empty part of the auto-hidden tab bar at \(opacity) went through it")
                }
            }
            checkLevels("auto-hidden", hidden)
        } else {
            failures.append("the auto-hidden tab bar had no panel")
        }
        // The bar keeps its opacity when it returns to the workspace.
        if let lowest = embedded.first {
            chrome.tabBarOpacity = lowest.opacity
            chrome.setAutoHideTabBar(false)
            if let look = measure("shown again", opacity: lowest.opacity, background: chrome, at: barCenter),
               abs(look.blur - lowest.look.blur) > 0.01 || abs(look.cover - lowest.look.cover) > 0.01
            {
                failures.append("the tab bar back in the workspace looked different: \(look), not \(lowest.look)")
            }
        }
        chrome.setAutoHideTabBar(false)
        _ = measure("shown again", opacity: 1, background: chrome, at: barCenter)
        return failures
    }

    /// Holding a file over a tab selects it like a click, as Finder's spring-loaded folders open. With `realDrag`,
    /// another application drags a file from a pane window through the workspace with the real pointer, so only
    /// `--spring-load-only` does that.
    @MainActor
    private static func checkSpringLoadedTabs(realDrag: Bool) -> [String] {
        let host = WorkspaceWindow(contentRect: NSRect(x: 200, y: 200, width: 720, height: 360),
                                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                   backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.isOpaque = false
        host.backgroundColor = .clear
        host.titlebarAppearsTransparent = true
        host.titleVisibility = .hidden
        host.isMovable = false
        host.level = .floating
        let chrome = WorkspaceChromeView(frame: .zero)
        host.contentView = chrome
        host.orderFrontRegardless()
        defer { host.close() }
        chrome.setTabBarPosition(.top)
        let tabs = chrome.setTabs([
            WorkspaceTabItem(id: UUID(), title: "Selected", selected: true),
            WorkspaceTabItem(id: UUID(), title: "Target", selected: false),
        ])
        let probe = TabSelectProbe()
        for (index, tab) in tabs.enumerated() {
            tab.select.tag = index
            tab.select.target = probe
            tab.select.action = #selector(TabSelectProbe.select(_:))
        }
        chrome.layoutSubtreeIfNeeded()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("WindowDock spring-load smoke.txt")
        try? Data("spring".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let fileBoard = NSPasteboard(name: NSPasteboard.Name("WindowDockSmoke.springFile.\(UUID())"))
        let tabBoard = NSPasteboard(name: NSPasteboard.Name("WindowDockSmoke.springTab.\(UUID())"))
        defer {
            fileBoard.releaseGlobally()
            tabBoard.releaseGlobally()
        }
        fileBoard.clearContents()
        fileBoard.writeObjects([file as NSURL])
        tabBoard.clearContents()
        tabBoard.setString("token", forType: workspaceTabDragType)
        let target = tabs[1]
        guard target.view.registeredDraggedTypes.contains(.fileURL) else {
            return ["a tab does not take part in spring-loading while a file is held over it"]
        }
        var failures: [String] = []
        func pump(until finished: () -> Bool) {
            while !finished() {
                if let event = NSApp.nextEvent(
                    matching: .any, until: Date(timeIntervalSinceNow: 0.02), inMode: .default, dequeue: true
                ) {
                    NSApp.sendEvent(event)
                }
            }
        }
        var backgrounds: Set<[CGFloat]> = []
        func wait(_ seconds: TimeInterval) {
            let end = Date(timeIntervalSinceNow: seconds)
            pump {
                backgrounds.insert(target.view.layer?.backgroundColor?.components ?? [])
                return Date() >= end
            }
        }
        let enabled = UserDefaults.standard.object(forKey: "com.apple.springing.enabled") as? Bool != false
        let delay = min(max(UserDefaults.standard.object(forKey: "com.apple.springing.delay") as? Double ?? 0.5, 0), 2)
        let location = target.view.convert(NSPoint(x: target.view.bounds.midX, y: target.view.bounds.midY), to: nil)
        let fileInfo = TabLayoutDragInfo(board: fileBoard, source: nil, window: host, location: location)
        let tabInfo = TabLayoutDragInfo(board: tabBoard, source: tabs[0].select, window: host, location: location)
        _ = tabs[0].view.draggingEntered(fileInfo)
        wait(delay + 0.3)
        tabs[0].view.draggingExited(fileInfo)
        _ = target.view.draggingEntered(tabInfo)
        wait(delay + 0.3)
        target.view.draggingExited(tabInfo)
        if probe.tags != [] {
            failures.append("a WindowDock tab or the selected tab was spring-loaded (\(probe.tags))")
        }
        // With no delay set in System Settings, any pause springs a tab, so only a delay shows these apart.
        if delay >= 0.1 {
            _ = target.view.draggingEntered(fileInfo)
            wait(delay * 0.6)
            target.view.draggingExited(fileInfo)
            // A file swept along the tab bar keeps moving, so it must not switch tabs on its way.
            _ = target.view.draggingEntered(fileInfo)
            for step in 1 ... 6 {
                wait(delay * 0.4)
                fileInfo.draggingLocation.x = location.x + CGFloat(step % 2 == 0 ? 0 : 10)
                _ = target.view.draggingUpdated(fileInfo)
            }
            if probe.tags != [] {
                failures.append("a file passing over a tab switched to it (\(probe.tags))")
            }
        } else {
            _ = target.view.draggingEntered(fileInfo)
        }
        backgrounds = []
        wait(delay + 0.4)
        target.view.draggingExited(fileInfo)
        if !enabled {
            if probe.tags != [] { failures.append("a tab spring-loaded although System Settings turned it off") }
            print("SKIP: spring-loading is turned off in System Settings, so no tab was held until it switched")
            return failures
        }
        if probe.tags != [1] {
            failures.append("holding a file over a tab did not select it like a click exactly once (\(probe.tags))")
        }
        if backgrounds.count < 3 {
            failures.append("a tab held under a file does not highlight and then flash as it switches")
        }
        probe.tags = []
        let screenLocation = host.convertPoint(
            toScreen: target.view.convert(NSPoint(x: target.view.bounds.midX, y: target.view.bounds.midY), to: nil)
        )
        chrome.updateSpringLoad(at: screenLocation, pasteboard: fileBoard)
        wait(delay + 0.3)
        for tab in tabs {
            tab.view.updateSpringLoad(at: .zero, pasteboard: fileBoard)
        }
        if probe.tags != [1] {
            failures.append("tracking the file drag over a tab did not switch it exactly once (\(probe.tags))")
        }
        guard realDrag else { return failures }

        probe.tags = []
        func screenPoint(_ view: NSView, x: CGFloat) -> NSPoint {
            host.convertPoint(toScreen: view.convert(NSPoint(x: x, y: view.bounds.midY), to: nil))
        }
        let over = screenPoint(target.select, x: target.select.bounds.midX)
        // Another application's window shown through the workspace's pane aperture, like Finder in a pane.
        let sourceFrame = NSRect(x: over.x - 60, y: host.frame.minY + 40, width: 120, height: 80)
        let backdrop = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        backdrop.isReleasedWhenClosed = false
        backdrop.contentView = RefusingDropView(frame: .zero)
        backdrop.orderFrontRegardless()
        defer { backdrop.close() }
        guard let executable = Bundle.main.executableURL else {
            return failures + ["the file-drag helper could not find its executable"]
        }
        let helper = Process()
        let helperInput = Pipe()
        let helperOutput = Pipe()
        helper.executableURL = executable
        helper.arguments = ["--file-drag-helper"]
            + [sourceFrame.minX, sourceFrame.minY, sourceFrame.width, sourceFrame.height].map { "\($0)" }
            + [file.path]
        helper.standardInput = helperInput
        helper.standardOutput = helperOutput
        do { try helper.run() } catch {
            return failures + ["the file-drag helper failed to launch: \(error.localizedDescription)"]
        }
        defer {
            helper.terminate()
            helper.waitUntilExit()
        }
        guard String(decoding: helperOutput.fileHandleForReading.availableData, as: UTF8.self)
            .hasPrefix("ready")
        else { return failures + ["the file-drag helper did not show its window"] }
        let reports = ChildProcessOutput()
        helperOutput.fileHandleForReading.readabilityHandler = { reports.append($0.availableData) }
        defer { helperOutput.fileHandleForReading.readabilityHandler = nil }
        chrome.setGrid(WorkspaceGridSize(columns: 1, rows: 1), activeCell: 0)
        chrome.layoutSubtreeIfNeeded()
        chrome.showManagedWindows(true)
        chrome.presentFrames([0: sourceFrame])
        host.orderFrontRegardless()
        wait(0.3)
        let start = NSPoint(x: sourceFrame.midX, y: sourceFrame.midY)
        let top = NSScreen.screens[0].frame.maxY
        let holdSteps = Int((delay + 0.8) / 0.05)
        let posted = DispatchSemaphore(value: 0)
        // The main thread keeps pumping events for the workspace, so the pointer is driven from another thread.
        DispatchQueue.global().async {
            let events = CGEventSource(stateID: .hidSystemState)
            func post(_ type: CGEventType, _ point: NSPoint, wait: useconds_t) {
                CGEvent(
                    mouseEventSource: events, mouseType: type,
                    mouseCursorPosition: CGPoint(x: point.x, y: top - point.y), mouseButton: .left
                )?.post(tap: .cghidEventTap)
                usleep(wait)
            }
            func drag(from: NSPoint, to: NSPoint, steps: Int) {
                for step in 1 ... steps {
                    let t = CGFloat(step) / CGFloat(steps)
                    post(.leftMouseDragged, NSPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t),
                         wait: 25000)
                }
            }
            post(.mouseMoved, start, wait: 150_000)
            post(.leftMouseDown, start, wait: 150_000)
            drag(from: start, to: over, steps: 16)
            for _ in 0 ..< holdSteps { post(.leftMouseDragged, over, wait: 50000) }
            drag(from: over, to: start, steps: 10)
            post(.leftMouseDragged, start, wait: 300_000)
            post(.leftMouseUp, start, wait: 300_000)
            posted.signal()
        }
        pump { posted.wait(timeout: .now()) == .success }
        let reported = Date(timeIntervalSinceNow: 3)
        pump { reports.lines.contains { $0.hasPrefix("ended ") } || Date() >= reported }
        let lines = reports.lines
        let operation = lines.first { $0.hasPrefix("ended ") }
            .flatMap { $0.split(separator: " ").dropFirst().first }.flatMap { UInt($0) }
        if !lines.contains("began") || operation == nil {
            failures.append("another application could not drag a file through the workspace's pane aperture "
                + "(\(lines))")
        } else {
            if probe.tags != [1] {
                failures.append("holding another application's file over a tab did not switch to it exactly once "
                    + "(\(probe.tags))")
            }
            // The pane's window took the drag where it started; it must take it again after the tab bar.
            if lines.filter({ $0 == "entered" }).count < 2 {
                failures.append("a file brought back from the tab bar did not reach the pane's window (\(lines))")
            }
        }
        if let operation, operation != 0 {
            failures.append("releasing the file over its own window dropped it (\(operation))")
        }
        return failures
    }

    /// Child process for `checkSpringLoadedTabs`: an inactive application whose window starts a file drag.
    @MainActor
    private static func runFileDragHelper(_ app: NSApplication, arguments: [String]) {
        let values = arguments.prefix(4).compactMap { Double($0) }
        guard values.count == 4, arguments.count == 5 else {
            fputs("file-drag helper needs x y width height file\n", stderr)
            exit(2)
        }
        app.setActivationPolicy(.accessory)
        let source = FileDragSource(file: URL(fileURLWithPath: arguments[4]))
        source.wantsLayer = true
        source.layer?.backgroundColor = NSColor.systemBlue.cgColor
        func report(_ line: String) {
            print(line)
            fflush(stdout)
        }
        source.onBegin = { report("began") }
        source.onEnter = { report("entered") }
        source.onEnd = { operation in report("ended \(operation.rawValue)") }
        let window = NSWindow(
            contentRect: NSRect(x: values[0], y: values[1], width: values[2], height: values[3]),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = source
        window.orderFrontRegardless()
        print("ready")
        fflush(stdout)
        DispatchQueue.global().async {
            while readLine() != nil {}
            exit(0)
        }
        withExtendedLifetime((source, window)) { app.run() }
    }

    @MainActor
    private static func checkTabStripFeedback() -> [String] {
        let host = WorkspaceWindow(contentRect: NSRect(x: 100, y: 100, width: 960, height: 640),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        let chrome = WorkspaceChromeView(frame: .zero)
        host.contentView = chrome
        host.orderBack(nil)
        defer { host.close() }
        var failures: [String] = []
        let first = WorkspaceTabItem(
            id: UUID(), title: "First", toolTip: "Safari — First", selected: true, displayed: true, pinned: true,
            tabSwitchTarget: true
        )
        let middle = WorkspaceTabItem(id: UUID(), title: "Middle", selected: false)
        let last = WorkspaceTabItem(id: UUID(), title: "Last", selected: false)
        func settle() {
            chrome.layoutSubtreeIfNeeded()
            CATransaction.flush()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.24))
        }
        for vertical in [false, true] {
            chrome.setTabBarPosition(vertical ? .left : .top)
            let existing = chrome.setTabs([first, last])
            if existing[0].select.accessibilityHelp() != "Safari — First"
                || existing[0].view.accessibilityHelp() != "Safari — First" {
                failures.append("hovering anywhere over the tab did not expose its app name and full title")
            }
            chrome.setWorkspaceName("Research workspace")
            if chrome.workspaceButton.toolTip != "Research workspace" {
                failures.append("hovering over the workspace name did not show its full name")
            }
            settle()
            for adding in [true, false] {
                let neighbor = existing[1].view
                func position(_ view: NSView, presented: Bool) -> CGFloat {
                    guard let layer = view.layer, let root = chrome.addButton.superview?.layer else { return .nan }
                    let current = presented ? layer.presentation() ?? layer : layer
                    let target = presented ? root.presentation() ?? root : root
                    let frame = current.convert(current.bounds, to: target)
                    return vertical ? frame.midY : frame.midX
                }
                let before = position(neighbor, presented: false)
                let firstBefore = position(existing[0].view, presented: false)
                let plusBefore = position(chrome.addButton, presented: false)
                let next = chrome.setTabs(adding ? [first, middle, last] : [first, last])
                chrome.revealTab(next[0].view)
                func between(_ value: CGFloat, _ a: CGFloat, _ b: CGFloat) -> Bool {
                    value.isFinite && value > min(a, b) + 1 && value < max(a, b) - 1
                }
                var samples: [(first: CGFloat, last: CGFloat, plus: CGFloat)] = []
                var entry: [(center: CGFloat, width: CGFloat)] = []
                let end = Date(timeIntervalSinceNow: 0.24)
                repeat {
                    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.009))
                    samples.append((position(existing[0].view, presented: true), position(neighbor, presented: true),
                                    position(chrome.addButton, presented: true)))
                    if adding, let layer = next[1].view.layer?.presentation(), layer.opacity > 0.05 {
                        entry.append((position(next[1].view, presented: true), layer.frame.width))
                    }
                } while Date() < end
                let after = position(neighbor, presented: false)
                let firstAfter = position(existing[0].view, presented: false)
                let plusAfter = position(chrome.addButton, presented: false)
                let sawSlide = samples
                    .contains { between($0.last, before, after) || between($0.first, firstBefore, firstAfter) }
                let sawPlus = samples.contains { between($0.plus, plusBefore, plusAfter) }
                let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                if adding {
                    let center = position(next[1].view, presented: false)
                    let width = next[1].view.frame.width
                    if entry.isEmpty || entry.contains(where: { abs($0.center - center) > 1.5 })
                        || entry.contains(where: { $0.width < width - 1 }) == reduce {
                        failures
                            .append(
                                "vertical=\(vertical): new tab should pop at \(center), not fly in: \(entry.prefix(4))"
                            )
                    }
                }
                if next.last?.view !== neighbor || max(abs(before - after), abs(firstBefore - firstAfter)) < 25
                    || sawSlide == reduce || (!vertical && (sawPlus == reduce || abs(plusBefore - plusAfter) < 25)) {
                    failures
                        .append(
                            "vertical=\(vertical) add=\(adding): first \(firstBefore)→\(firstAfter), last \(before)→\(after), slide=\(sawSlide); + \(plusBefore)→\(plusAfter), slide=\(sawPlus); reduce=\(reduce), samples=\(samples.prefix(4))"
                        )
                }
            }
        }
        let groups = chrome.setTabs([first, last]).map(\.view)
        for group in groups {
            guard group.trackingAreas.contains(where: {
                      $0.owner === group && $0.options.contains([.mouseEnteredAndExited, .inVisibleRect])
                  }), let enter = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [],
                                                         timestamp: 0, windowNumber: host.windowNumber,
                                                         context: nil, eventNumber: 1, trackingNumber: 0,
                                                         userData: nil),
                let exit = NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [],
                                                  timestamp: 0, windowNumber: host.windowNumber,
                                                  context: nil, eventNumber: 2, trackingNumber: 0, userData: nil)
            else { return failures + ["missing tab-wide mouse tracking"] }
            group.mouseExited(with: exit)
            let base = group.layer?.backgroundColor
            let border = group.layer?.borderColor
            group.mouseEntered(with: enter)
            if group.layer?.backgroundColor == base || group.layer?.borderColor != border {
                failures.append("hover did not change the tab fill independently of the selection border")
            }
            guard let close = group.arrangedSubviews.last as? NSButton,
                  close.trackingAreas.contains(where: { $0.options.contains(.mouseEnteredAndExited) })
            else { return failures + ["the close button does not track its own hover"] }
            let tabFill = group.layer?.backgroundColor
            close.mouseEntered(with: enter)
            if (close.layer?.backgroundColor?.alpha ?? 0) < 0.22 || group.layer?.backgroundColor != tabFill {
                failures.append("the × did not gain a stronger local highlight over the hovered tab")
            }
            close.mouseExited(with: exit)
            if (close.layer?.backgroundColor?.alpha ?? 0) != 0 || group.layer?.backgroundColor != tabFill {
                failures.append("leaving × did not clear just its highlight")
            }
            group.mouseExited(with: exit)
            if group.layer?.backgroundColor != base { failures.append("tab remained highlighted after mouse exit") }
        }
        for closesWindow in [false, true] {
            chrome.closesWindowsOnRelease = closesWindow
            let close = chrome.setTabs([first, last])[0].close
            chrome.layoutSubtreeIfNeeded()
            let label = closesWindow ? L("ウィンドウを閉じる") : L("元の位置に戻してタブから解除")
            guard let cell = close.cell else { return failures + ["missing close button cell"] }
            if close.image == nil || cell.imageRect(forBounds: close.bounds).intersection(close.bounds).isEmpty
                || !cell.titleRect(forBounds: close.bounds).isEmpty {
                failures.append("the tab close button did not draw just its × for \(label)")
            }
            if close.toolTip != label || close.accessibilityLabel() != label {
                failures.append("the tab close button lost its action description for \(label)")
            }
        }
        // A solid glyph makes a fade distinguishable from either clipping or an ellipsis in the bitmap.
        for count in [3, 80] {
            let name = String(repeating: "█", count: count)
            let tab = chrome.setTabs([WorkspaceTabItem(id: first.id, title: name, selected: true)])[0]
            chrome.layoutSubtreeIfNeeded()
            let button = tab.select
            guard let bitmap = button.bitmapImageRepForCachingDisplay(in: button.bounds) else {
                return failures + ["could not render the tab name"]
            }
            button.cacheDisplay(in: button.bounds, to: bitmap)
            let ink = (0 ..< bitmap.pixelsWide).map { x in
                (0 ..< bitmap.pixelsHigh).compactMap { bitmap.colorAt(x: x, y: $0)?.alphaComponent }.max() ?? 0
            }
            let scale = CGFloat(bitmap.pixelsWide) / button.bounds.width
            // Sample inside the solid run, not the antialiased seams between glyphs.
            let solid = ink[Int(5 * scale)]
            guard solid > 0.1, let lastInk = ink.lastIndex(where: { $0 > solid * 0.02 }),
                  let lastOpaque = ink.lastIndex(where: { $0 > solid * 0.85 }) else {
                return failures + ["could not find the drawn tab name (\(count) glyphs)"]
            }
            let fadedWidth = CGFloat(lastInk - lastOpaque) / scale
            if (count == 3 ? fadedWidth > 2 : !(3 ... 6).contains(fadedWidth))
                || button.accessibilityHelp() != name || button.title != name {
                failures.append("expected only the overflowing title to fade: \(count) glyphs, \(fadedWidth)pt fade")
            }
            guard count == 80 else { continue }
            for (compact, position): (Bool, TabBarPosition) in [(false, .top), (true, .top),
                                                                (false, .left), (true, .left)] {
                chrome.compactTabBar = compact
                chrome.setTabBarPosition(position)
                let neighbors = chrome.setTabs([
                    WorkspaceTabItem(id: first.id, title: name, selected: true), last,
                ])
                chrome.layoutSubtreeIfNeeded()
                let event = TabBarTrackingEvent()
                let frames = neighbors.map(\.view.frame)
                tab.view.mouseEntered(with: event)
                chrome.layoutSubtreeIfNeeded()
                let closeFrame = tab.close.frame
                let hitPoint = chrome.convert(NSPoint(x: closeFrame.midX, y: closeFrame.midY), from: tab.view)
                func textEnd() -> CGFloat? {
                    guard let image = button.bitmapImageRepForCachingDisplay(in: button.bounds) else { return nil }
                    button.cacheDisplay(in: button.bounds, to: image)
                    let last = (0 ..< image.pixelsWide).last { x in
                        (0 ..< image.pixelsHigh).contains { (image.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.02 }
                    }
                    return last
                        .map { button.frame.minX + CGFloat($0 + 1) * button.bounds.width / CGFloat(image.pixelsWide) }
                }
                let hoveredEnd = textEnd()
                tab.view.mouseExited(with: event)
                chrome.layoutSubtreeIfNeeded()
                let idleEnd = textEnd()
                if let idleEnd, let hoveredEnd {
                    if idleEnd < closeFrame.maxX - 2 || hoveredEnd > closeFrame.minX
                        || idleEnd - hoveredEnd < closeFrame.width || neighbors.map(\.view.frame) != frames
                        || chrome.hitTest(hitPoint) !== button {
                        failures
                            .append(
                                "\(position), compact=\(compact): idle title did not use the × slot without moving tabs: \(idleEnd), \(hoveredEnd), \(closeFrame)"
                            )
                    }
                    tab.view.mouseEntered(with: event)
                    chrome.layoutSubtreeIfNeeded()
                    if textEnd() != hoveredEnd || chrome.hitTest(hitPoint) !== tab.close
                        || neighbors.map(\.view.frame) != frames {
                        failures
                            .append(
                                "\(position), compact=\(compact): hover did not clear text for a clickable × in place"
                            )
                    }
                    tab.view.mouseExited(with: event)
                    chrome.layoutSubtreeIfNeeded()
                    if textEnd() != idleEnd || neighbors.map(\.view.frame) != frames {
                        failures
                            .append(
                                "\(position), compact=\(compact): leaving hover did not restore the full-width title"
                            )
                    }
                } else { failures.append("could not measure the title before and after hover") }
            }
        }
        return failures
    }

    @MainActor
    private static func checkCommonTabTitlePrefixes() -> [String] {
        let host = WorkspaceWindow(contentRect: NSRect(x: 100, y: 100, width: 1200, height: 600),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        let chrome = WorkspaceChromeView(frame: .zero)
        host.contentView = chrome
        defer { host.close() }
        let prefix = String(repeating: "█", count: 40)
        var items = [
            WorkspaceTabItem(id: UUID(), title: prefix + "A    Z", selected: true, applicationID: "app.one"),
            WorkspaceTabItem(id: UUID(), title: prefix + "B    Z", selected: false, applicationID: "app.one"),
            WorkspaceTabItem(id: UUID(), title: prefix + "Other", selected: false, applicationID: "app.two"),
            WorkspaceTabItem(id: UUID(), title: "Settings", selected: false, applicationID: "app.one"),
        ]
        let tabs = chrome.setTabs(items)
        chrome.layoutSubtreeIfNeeded()
        let cells = tabs.compactMap { $0.select.cell as? WorkspaceTabButtonCell }
        guard cells.count == items.count else { return ["missing tab title cells"] }
        var failures: [String] = []
        if cells.map(\.commonTitlePrefix) != [prefix, prefix, "", ""] {
            failures.append("an unrelated tab from the same app prevented a matching pair from shortening its titles")
        }
        let button = tabs[0].select
        func ink() -> (columns: [CGFloat], scale: CGFloat)? {
            guard let bitmap = button.bitmapImageRepForCachingDisplay(in: button.bounds) else { return nil }
            button.cacheDisplay(in: button.bounds, to: bitmap)
            let columns = (0 ..< bitmap.pixelsWide).map { x in
                (0 ..< bitmap.pixelsHigh).compactMap { bitmap.colorAt(x: x, y: $0)?.alphaComponent }.max() ?? 0
            }
            return (columns, CGFloat(bitmap.pixelsWide) / button.bounds.width)
        }
        func longestGap(_ columns: [CGFloat], scale: CGFloat) -> CGFloat {
            guard let first = columns.firstIndex(where: { $0 > 0.1 }),
                  let last = columns.lastIndex(where: { $0 > 0.1 }) else { return 0 }
            var longest = 0, run = 0
            for alpha in columns[first ... last] {
                run = alpha < 0.02 ? run + 1 : 0
                longest = max(longest, run)
            }
            return CGFloat(longest) / scale
        }
        guard let shortened = ink(), let font = button.font else {
            return ["could not render a shortened same-app tab name"]
        }
        let minimumGap = NSAttributedString(string: "   ", attributes: [.font: font]).size().width
        if shortened.columns[Int(2 * shortened.scale)] >= shortened.columns[Int(30 * shortened.scale)] * 0.7
            || longestGap(shortened.columns, scale: shortened.scale) < minimumGap {
            failures
                .append(
                    "shortened title: leading alpha \(shortened.columns[Int(2 * shortened.scale)]), solid alpha \(shortened.columns[Int(30 * shortened.scale)]), suffix gap \(longestGap(shortened.columns, scale: shortened.scale))pt"
                )
        }
        let frames = tabs.map(\.view.frame)
        chrome.shortensCommonTabPrefixes = false
        guard let full = ink() else { return ["could not render an unshortened same-app tab name"] }
        if cells.contains(where: { !$0.commonTitlePrefix.isEmpty })
            || longestGap(full.columns, scale: full.scale) > 2
            || full.columns[Int(2 * full.scale)] <= shortened.columns[Int(2 * shortened.scale)] * 1.5
            || frames != tabs.map(\.view.frame) || button.title != items[0].title
            || button.accessibilityHelp() != items[0].title {
            failures.append("disabling prefix shortening did not restore the original name without resizing tabs")
        }
        chrome.shortensCommonTabPrefixes = true
        items[0].title = "1: " + prefix + "A    Z"
        items[0].titleLeadingText = "1: "
        items[1].title = "2: " + prefix + "B    Z"
        items[1].titleLeadingText = "2: "
        chrome.updateTabs(items)
        if cells.map(\.commonTitlePrefix) != [prefix, prefix, "", ""] || cells[0].titleLeadingText != "1: " {
            failures.append("pane labels prevented matching the actual window names")
        }
        items[0].title = "Project A"
        items[1].title = "Project B"
        items[0].titleLeadingText = ""
        items[1].titleLeadingText = ""
        chrome.updateTabs(items)
        guard let fitting = ink() else { return ["could not render a fitting same-app tab name"] }
        chrome.shortensCommonTabPrefixes = false
        if ink()?.columns != fitting.columns {
            failures.append("a fully fitting title was shortened or faded at its leading edge")
        }
        chrome.shortensCommonTabPrefixes = true
        items[1].title = "Unrelated"
        chrome.updateTabs(items)
        if cells.contains(where: { !$0.commonTitlePrefix.isEmpty }) {
            failures.append("a title change left a stale shared prefix")
        }
        items[1].title = "Project B"
        chrome.updateTabs(items)
        chrome.setTabs([items[0], items[2]])
        if !cells[0].commonTitlePrefix.isEmpty {
            failures.append("removing the other same-app tab left the remaining title shortened")
        }
        chrome.clearTabs()
        let only = chrome.setTabs([
            WorkspaceTabItem(id: UUID(), title: "Project C", selected: true, applicationID: "app.one"),
        ])[0]
        if (only.select.cell as? WorkspaceTabButtonCell)?.commonTitlePrefix != "" {
            failures.append("clearing the tabs left old names participating in prefix matching")
        }
        return failures
    }

    /// Faint icons under the start of titled tabs, or no icons, give their names the icon's width without resizing
    /// tabs; pinned and icon-only tabs keep their opaque icons.
    @MainActor
    private static func checkTabIconStyles() -> [String] {
        let host = WorkspaceWindow(contentRect: NSRect(x: 100, y: 100, width: 1200, height: 600),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        let chrome = WorkspaceChromeView(frame: .zero)
        host.contentView = chrome
        defer { host.close() }
        let icon = NSWorkspace.shared.icon(forFile: "/System/Applications/TextEdit.app")
        // Takes the icon's place without drawing, so the first ink is where the name starts.
        let clear = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in true }
        let solid = String(repeating: "█", count: 80)
        let half = String(repeating: "█", count: 30)
        let items = [
            WorkspaceTabItem(id: UUID(), title: "Pinned", icon: icon, selected: false, tabPinned: true),
            WorkspaceTabItem(id: UUID(), title: solid, icon: clear, selected: true),
            WorkspaceTabItem(id: UUID(), title: "    ", icon: icon, selected: false),
            WorkspaceTabItem(id: UUID(), title: CombinedTabTitle.joined([half, half]), selected: false,
                             paneGroup: true, combinedWindows: [(half, clear), (half, clear)]),
        ]
        let tabs = chrome.setTabs(items)
        chrome.layoutSubtreeIfNeeded()
        func columns(_ button: NSButton) -> [CGFloat]? {
            guard let bitmap = button.bitmapImageRepForCachingDisplay(in: button.bounds) else { return nil }
            button.cacheDisplay(in: button.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / button.bounds.width
            // One value per point.
            return (0 ..< Int(button.bounds.width)).map { point in
                (Int(CGFloat(point) * scale) ..< Int(CGFloat(point + 1) * scale)).flatMap { x in
                    (0 ..< bitmap.pixelsHigh).compactMap { bitmap.colorAt(x: x, y: $0)?.alphaComponent }
                }.max() ?? 0
            }
        }
        func nameStart(_ tab: WorkspaceChromeView.Tab) -> Int? {
            columns(tab.select)?.firstIndex { $0 > 0.5 }
        }
        func iconAlpha() -> CGFloat? {
            columns(tabs[2].select).map { $0.prefix(24).max() ?? 0 }
        }
        let frames = tabs.map(\.view.frame)
        var failures: [String] = []
        guard let besideStart = nameStart(tabs[1]), let besideCombined = nameStart(tabs[3]),
              let opaque = iconAlpha() else { return ["could not render tabs with icons beside their names"] }
        if besideStart < 16 || besideCombined < 14 || opaque < 0.9 {
            failures.append("icons beside names: name starts \(besideStart)pt, combined \(besideCombined)pt, "
                + "icon alpha \(opaque)")
        }
        chrome.underlaysTabIcons = true
        chrome.layoutSubtreeIfNeeded()
        guard let underStart = nameStart(tabs[1]), let underCombined = nameStart(tabs[3]),
              let faint = iconAlpha() else { return ["could not render tabs with underlaid icons"] }
        if underStart > 4 || underCombined > 4 || !(0.15 ... 0.5).contains(faint) {
            failures.append("underlaid icons: name starts \(underStart)pt, combined \(underCombined)pt, "
                + "icon alpha \(faint)")
        }
        var alphas: [CGFloat] = []
        for level in UnderlaidTabIconOpacitySettings.levels {
            chrome.underlaidTabIconOpacity = level
            guard let alpha = iconAlpha() else { return ["could not render underlaid icons at \(level)"] }
            alphas.append(alpha)
            if abs(alpha - level) > 0.1 { failures.append("underlaid icon opacity \(level) drew alpha \(alpha)") }
        }
        if alphas != alphas.sorted() || Set(alphas).count != alphas.count {
            failures.append("higher underlaid icon opacities did not draw stronger icons: \(alphas)")
        }
        chrome.underlaidTabIconOpacity = UnderlaidTabIconOpacitySettings.defaultLevel
        if tabs[0].select.imagePosition != .imageOnly || tabs[2].select.image == nil
            || tabs.map(\.view.frame) != frames {
            failures.append("underlaid icons changed pinned tabs, dropped icons or resized tabs")
        }
        chrome.showsTabIconsOnly = true
        chrome.layoutSubtreeIfNeeded()
        if tabs.contains(where: { $0.select.imagePosition != .imageOnly }) {
            failures.append("icon-only tabs did not keep opaque icons with underlaid icons enabled")
        }
        chrome.showsTabIconsOnly = false
        chrome.underlaysTabIcons = false
        chrome.layoutSubtreeIfNeeded()
        if nameStart(tabs[1]) != besideStart || tabs[1].select.imagePosition != .imageLeading
            || tabs.map(\.view.frame) != frames {
            failures.append("turning underlaid icons off did not restore icons beside names")
        }
        // Hidden icons leave names their place, even when underlaid icons are also on, and keep tab sizes.
        for underlaid in [false, true] {
            chrome.underlaysTabIcons = underlaid
            chrome.hidesTabIcons = true
            chrome.layoutSubtreeIfNeeded()
            guard let start = nameStart(tabs[1]), let combined = nameStart(tabs[3]), let alpha = iconAlpha() else {
                return failures + ["could not render tabs with hidden icons"]
            }
            if start > 4 || combined > 4 || alpha > 0.02 || tabs.map(\.view.frame) != frames {
                failures.append("hidden icons (underlaid \(underlaid)): name starts \(start)pt, combined "
                    + "\(combined)pt, icon alpha \(alpha), frames kept \(tabs.map(\.view.frame) == frames)")
            }
            if tabs[0].select.imagePosition != .imageOnly {
                failures.append("hiding icons removed the pinned tab's icon")
            }
            chrome.hidesTabIcons = false
        }
        chrome.underlaysTabIcons = false
        chrome.hidesTabIcons = true
        chrome.showsTabIconsOnly = true
        chrome.layoutSubtreeIfNeeded()
        if tabs.contains(where: { $0.select.imagePosition != .imageOnly }) {
            failures.append("icon-only tabs lost their icons with hidden icons enabled")
        }
        chrome.showsTabIconsOnly = false
        chrome.hidesTabIcons = false
        chrome.layoutSubtreeIfNeeded()
        if nameStart(tabs[1]) != besideStart || nameStart(tabs[3]) != besideCombined
            || (iconAlpha() ?? 0) < 0.9 || tabs[1].select.imagePosition != .imageLeading {
            failures.append("showing icons again did not restore icons beside names")
        }
        chrome.groupsTabsByApp = true
        let grouped = chrome.setTabs([true, false].map {
            WorkspaceTabItem(id: UUID(), title: "Document", icon: icon, selected: $0,
                             hasManagedWindow: true, applicationID: "documents")
        })[0]
        chrome.layoutSubtreeIfNeeded()
        guard let centered = nameStart(grouped) else { return failures + ["missing grouped app icon"] }
        chrome.showsTabPanda = true
        let button = grouped.select.convert(grouped.select.bounds, to: chrome.tabs)
        if nameStart(grouped) != centered || (chrome.tabs.panda?.layer.frame.minX ?? 0) < button.midX + 8 {
            failures.append("grouped icon moved from \(centered) to \(nameStart(grouped) ?? -1) with the panda")
        }
        return failures
    }

    @MainActor
    private static func checkPandaAfterClosingTabs() -> [String] {
        let host = WorkspaceWindow(contentRect: NSRect(x: 100, y: 100, width: 1000, height: 500),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        defer { host.close() }
        let chrome = WorkspaceChromeView(frame: .zero)
        host.contentView = chrome
        chrome.showsTabPanda = true
        let tracking = TabBarTrackingEvent()
        tracking.area = chrome.addButton.superview?.trackingAreas.first { $0.owner === chrome }
        var failures: [String] = []
        for grouped in [true, false] {
            chrome.groupsTabsByApp = grouped
            var items = (0 ..< 5).map {
                WorkspaceTabItem(id: UUID(), title: "Tab \($0)", icon: NSApp.applicationIconImage, selected: $0 == 2,
                                 hasManagedWindow: true, applicationID: "app.\($0)")
            }
            var tabs = chrome.setTabs(items)
            host.orderBack(nil)
            chrome.revealTab(tabs[2].view)
            func check(_ label: String) {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
                guard let selected = items.firstIndex(where: \.selected),
                      let panda = chrome.tabs.panda?.layer, panda.superlayer != nil else {
                    failures.append("missing panda after \(label)")
                    return
                }
                let button = tabs[selected].select
                let frame = button.convert(button.bounds, to: chrome.tabs)
                let gap = grouped ? panda.frame.minX - frame.midX - 8 : panda.frame.minX - frame.minX - 17
                if abs(gap - 4) > 1 || !frame.contains(panda.frame) {
                    failures.append("grouped=\(grouped) \(label): panda \(panda.frame) misplaced in \(frame)")
                }
            }
            check("initial layout")
            for index in [4, 0, 1] {
                if index != 0 { chrome.mouseEntered(with: tracking) }
                if items.remove(at: index).selected { items[index].selected = true }
                tabs = chrome.setTabs(items)
                if let selected = items.firstIndex(where: \.selected) { chrome.revealTab(tabs[selected].view) }
                check("closing \(index)")
                if index == 0, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                   let panda = chrome.tabs.panda?.layer, panda.presentation()?.position == panda.position {
                    failures.append("grouped=\(grouped): resizing interrupted the walk after closing a tab on the left")
                }
                chrome.mouseExited(with: tracking)
                chrome.layoutSubtreeIfNeeded()
                check("leaving the bar after closing \(index)")
            }
        }
        return failures
    }

    @MainActor
    private static func checkTabPanda() -> [String] {
        let host = WorkspaceWindow(contentRect: NSRect(x: 100, y: 100, width: 780, height: 500),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        let chrome = WorkspaceChromeView(frame: .zero)
        host.contentView = chrome
        defer { host.close() }
        var items = (0 ..< 3).map {
            WorkspaceTabItem(id: UUID(), title: "Tab \($0)", icon: NSImage(systemSymbolName: "folder",
                                                                           accessibilityDescription: nil),
                             selected: $0 == 0, tabSwitchTarget: $0 == 0)
        }
        let tabs = chrome.setTabs(items)
        host.orderBack(nil)
        chrome.revealTab(tabs[0].view)
        let strip = chrome.tabs
        let originalHeight = strip.bounds.height
        let border = tabs[0].view.layer?.borderWidth
        guard strip.panda == nil else { return ["tab panda was on by default"] }

        chrome.showsTabPanda = true
        chrome.revealTab(tabs[0].view)
        guard let panda = strip.panda?.layer, panda.superlayer != nil,
              let asleep = panda.contents as AnyObject? else { return ["missing tab panda"] }
        func besideIcon(_ tab: WorkspaceChromeView.Tab) -> Bool {
            let button = tab.select.convert(tab.select.bounds, to: strip)
            return button.contains(panda.frame) && panda.frame.minX >= button.minX + 16
                && panda.frame.minX < button.minX + 26 && strip.visibleRect.contains(panda.frame)
        }
        var failures: [String] = []
        if !besideIcon(tabs[0]) || tabs[0].view.layer?.borderWidth != border || strip.bounds.height != originalHeight {
            failures.append("panda did not fit beside the icon without changing the tab height: \(panda.frame)")
        }
        let start = panda.position
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let breathing = (panda.animation(forKey: "rest") as? CAKeyframeAnimation)?.values ?? []
        func isBreathing() -> Bool {
            let current = panda.presentation()?.contents as AnyObject?
            return breathing.contains { $0 as AnyObject === current }
        }
        if !reduce {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.35))
            if panda.presentation()?.contents as AnyObject? === asleep || !isBreathing() {
                failures.append("sleeping panda did not breathe")
            }
        }
        items[0].selected = false
        items[0].tabSwitchTarget = false
        items[1].selected = true
        items[1].tabSwitchTarget = true
        chrome.setTabs(items)
        chrome.revealTab(tabs[1].view)
        if !besideIcon(tabs[1]) || tabs[1].view.layer?.borderWidth != border {
            failures.append("panda and selection border did not target the second tab")
        }
        if reduce {
            if panda.animationKeys()?.isEmpty == false { failures.append("panda ignored Reduce Motion") }
        } else {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.18))
            if panda.presentation()?.position != start || isBreathing() {
                failures.append("panda did not wake up in place")
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.55))
            let walking = panda.presentation()?.position.x ?? start.x
            if walking <= start.x || walking >= panda.position.x { failures.append("panda did not walk between tabs") }
        }
        chrome.setTabs([items[1], items[0], items[2]])
        chrome.revealTab(tabs[1].view)
        if !besideIcon(tabs[1]) { failures.append("panda did not follow the reordered tab") }
        if !reduce {
            if (panda.presentation()?.position.x ?? start.x) <= start.x {
                failures.append("panda jumped instead of turning back mid-walk")
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.5))
            if panda.presentation()?.position != start || !isBreathing() {
                failures.append("panda did not resume breathing on arrival")
            }
        }
        if let screen = host.screen {
            host.setFrameOrigin(NSPoint(x: screen.visibleFrame.minX, y: screen.visibleFrame.maxY - host.frame.height))
        }
        chrome.setAutoHideTabBar(true)
        chrome.setAutoHiddenToolbarVisible(true)
        chrome.revealTab(tabs[1].view)
        let beforeHide = strip.window?.convertToScreen(strip.convert(panda.frame, to: nil)) ?? .zero
        chrome.setAutoHiddenToolbarVisible(false)
        if !reduce {
            guard let panel = strip.panda?.jumpPanel, panel.isVisible, panel.ignoresMouseEvents,
                  chrome.autoHiddenToolbarPanel?.isVisible == false,
                  let sprite = panel.contentView?.layer?.sublayers?.first else {
                return failures + ["panda did not linger alone after the tab bar hid"]
            }
            CATransaction.flush()
            var lowest = beforeHide.minY
            for _ in 0 ..< 10 {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.04))
                let current = panel.convertToScreen(sprite.presentation()?.frame ?? sprite.frame)
                lowest = min(lowest, current.minY)
            }
            if lowest < beforeHide.minY - 0.5 {
                failures.append("panda dropped on auto-hide: \(beforeHide.minY) → \(lowest), panel \(panel.frame)")
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
            let moving = sprite.presentation()
            if (moving?.frame.minY ?? 0) <= sprite.frame.minY || (moving?.opacity ?? 1) >= 1 {
                failures.append("panda did not jump up and fade")
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.45))
            if panel.isVisible { failures.append("jump panel remained visible") }
        }
        chrome.setAutoHideTabBar(false)
        chrome.showsTabPanda = false
        if panda.superlayer != nil || panda.animationKeys()?.isEmpty == false || strip.bounds.height != originalHeight {
            failures.append("turning off the panda did not restore the original tab bar")
        }
        chrome.wrapsCrowdedTabs = true
        chrome.showsTabPanda = true
        items += (3 ..< 18).map { WorkspaceTabItem(id: UUID(), title: "Tab \($0)", selected: $0 == 17) }
        items[1].selected = false
        let last = chrome.setTabs(items)[17].view
        chrome.revealTab(last)
        guard let marker = strip.panda?.layer else { return failures + ["panda was not restored"] }
        if strip.secondRow == nil || !last.frame.contains(marker.frame) {
            failures.append("panda did not fit inside the second row")
        }
        chrome.setTabBarPosition(.left)
        chrome.revealTab(last)
        if !strip.visibleRect.contains(marker.frame) || !last.frame.contains(marker.frame) {
            failures.append("the vertical tab bar did not reveal the panda with the selected tab")
        }
        chrome.setTabs([])
        chrome.layoutSubtreeIfNeeded()
        if marker.superlayer != nil { failures.append("panda remained on an empty strip") }
        return failures + checkPandaAfterClosingTabs() + checkPandaBesideTabMarks()
    }

    /// The speaker, other-desktop and pin marks, and pinning the tab, leave the panda its full size without covering
    /// the marks, beside a grouped tab's centered icon too. A vertical bar at its narrowest keeps its width and
    /// makes room below the icon instead.
    @MainActor
    private static func checkPandaBesideTabMarks() -> [String] {
        let host = WorkspaceWindow(contentRect: NSRect(x: 100, y: 100, width: 700, height: 500),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        defer { host.close() }
        let chrome = WorkspaceChromeView(frame: .zero)
        host.contentView = chrome
        chrome.showsTabPanda = true
        let marks: [(label: String, audio: Bool, pin: Bool, otherSpace: Bool, tabPinned: Bool)] = [
            ("no mark", false, false, false, false),
            ("speaker", true, false, false, false),
            ("pin", false, true, false, false),
            ("speaker and pin", true, true, false, false),
            ("other desktop", false, false, true, false),
            ("speaker, pin and other desktop", true, true, true, false),
            ("pinned tab", false, false, false, true),
        ]
        let narrowest = CGFloat(VerticalTabBarWidthSettings.pointRange.lowerBound)
        var failures: [String] = []
        for position in [TabBarPosition.top, .left] {
            chrome.setTabBarPosition(position)
            chrome.setVerticalTabBarWidth(narrowest)
            for grouped in [true, false] {
                chrome.groupsTabsByApp = grouped
                for mark in marks {
                    var items = (0 ..< 6).map {
                        WorkspaceTabItem(id: UUID(), title: "Tab \($0)", icon: NSApp.applicationIconImage,
                                         selected: $0 == 2, hasManagedWindow: true, applicationID: "app.\($0)")
                    }
                    items[2].playingAudio = mark.audio
                    items[2].pinned = mark.pin
                    items[2].onOtherSpace = mark.otherSpace
                    items[2].tabPinned = mark.tabPinned
                    let tabs = chrome.setTabs(items)
                    let tab = tabs[2]
                    let label = "\(position) grouped=\(grouped) \(mark.label)"
                    host.orderBack(nil)
                    chrome.revealTab(tab.view)
                    chrome.layoutSubtreeIfNeeded()
                    guard let panda = chrome.tabs.panda?.layer, panda.superlayer != nil else {
                        failures.append("\(label): missing panda")
                        continue
                    }
                    let button = tab.select.convert(tab.select.bounds, to: chrome.tabs)
                    let group = tab.view.convert(tab.view.bounds, to: chrome.tabs)
                    let shown = ([tab.select.audioIndicator, tab.select.otherSpaceIndicator, tab.close] as [NSView?]
                        + tab.view.subviews.filter { $0.toolTip == L("固定中") })
                        .compactMap { $0 }.filter { !$0.isHidden }
                        .map { $0.convert($0.bounds, to: chrome.tabs) }
                    // Only a vertical bar may put the panda below the icon, within the tab.
                    let room = position.isVertical && panda.frame.maxY <= button.minY ? group : button
                    if panda.frame.size != TabPanda.size || !room.contains(panda.frame)
                        || shown.contains(where: { $0.intersects(panda.frame) }) {
                        failures.append("\(label): panda \(panda.frame) in \(button) of \(group), marks \(shown)")
                    }
                    if position.isVertical, mark.label == "no mark", group.height != tabs[1].view.frame.height {
                        failures.append("\(label): the tab grew to \(group.height) though the panda fit by its icon")
                    }
                    let pandaCenter = NSPoint(x: panda.frame.midX, y: panda.frame.midY)
                    if let strip = chrome.tabs.superview,
                       chrome.tabs.hitTest(strip.convert(pandaCenter, from: chrome.tabs)) !== tab.select {
                        failures.append("\(label): clicking the panda did not reach the tab")
                    }
                    if position.isVertical, group.width > chrome.tabs.visibleRect.width + 0.5 {
                        failures.append("\(label): the tab widened the vertical bar to \(group.width)")
                    }
                }
            }
        }
        chrome.setTabBarPosition(.top)
        return failures
    }

    /// With app colors on, the tabs of one application, including a combined tab of only its windows, share a tint
    /// that others don't; a tab without an application stays plain. Tabs keep their colors when reordered, and
    /// turning the setting off restores the plain backgrounds.
    @MainActor
    private static func checkTabAppColors() -> [String] {
        let host = WorkspaceWindow(contentRect: NSRect(x: 100, y: 100, width: 1200, height: 600),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        let chrome = WorkspaceChromeView(frame: .zero)
        host.contentView = chrome
        defer { host.close() }
        let items = [
            WorkspaceTabItem(id: UUID(), title: "One A", selected: true, applicationID: "app.one"),
            WorkspaceTabItem(id: UUID(), title: "One B", selected: false, applicationID: "app.one"),
            WorkspaceTabItem(id: UUID(), title: "Two", selected: false, applicationID: "app.two"),
            WorkspaceTabItem(id: UUID(), title: "Plain", selected: false),
            WorkspaceTabItem(id: UUID(), title: CombinedTabTitle.joined(["One C", "One D"]), selected: false,
                             applicationID: "app.one", paneGroup: true,
                             combinedWindows: [("One C", nil), ("One D", nil)]),
        ]
        let tabs = chrome.setTabs(items)
        chrome.layoutSubtreeIfNeeded()
        func backgrounds() -> [CGColor?] { tabs.map { $0.view.layer?.backgroundColor } }
        let plain = backgrounds()
        var failures: [String] = []
        if tabs.contains(where: { $0.view.appColor != nil }) {
            failures.append("tabs were colored by app while the setting was off")
        }
        chrome.colorsTabsByApp = true
        let colors = tabs.map(\.view.appColor)
        let colored = backgrounds()
        if colors[0] == nil || colors[1] != colors[0] || colors[4] != colors[0] || colors[2] == nil
            || colors[2] == colors[0] || colors[3] != nil {
            failures.append("app colors were not shared by one app's tabs and distinct from another app's: \(colors)")
        }
        if colored[1] == plain[1] || colored[2] == plain[2] || colored[0] == plain[0] || colored[3] != plain[3]
            || colored[1] == colored[2] || colored[0] == colored[1] {
            failures.append("app colors did not tint the tabs while keeping the selected tab distinct")
        }
        chrome.setTabs(Array(items.reversed()))
        if tabs.map(\.view.appColor) != colors {
            failures.append("reordering tabs changed their app colors")
        }
        chrome.setTabs(items)
        chrome.colorsTabsByApp = false
        if tabs.contains(where: { $0.view.appColor != nil }) || backgrounds() != plain {
            failures.append("turning app colors off did not restore the plain tab backgrounds")
        }
        return failures + checkTabIconColors(chrome)
    }

    @MainActor
    /// With app grouping, an app's icon stands for its most recently used window when none of its windows is selected
    /// or shown, and its chooser marks that window. Choices stop growing at a reasonable width and line count.
    private static func checkAppTabRecentWindowAndChoiceSize() -> [String] {
        let host = WorkspaceWindow(contentRect: NSRect(x: 100, y: 100, width: 900, height: 500),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        let chrome = WorkspaceChromeView(frame: .zero)
        chrome.tabPointerLocation = { .zero }
        host.contentView = chrome
        defer {
            chrome.dismissAppTabChooser()
            host.close()
        }
        chrome.groupsTabsByApp = true
        host.orderFrontRegardless()
        var failures: [String] = []
        let event = TabBarTrackingEvent()
        func buttons(in view: NSView) -> [NSButton] {
            let children = view.subviews.flatMap(buttons(in:))
            return (view as? NSButton).map { [$0] + children } ?? children
        }
        func choice(_ title: String) -> NSButton? {
            NSApp.windows.filter { $0 !== host && $0.isVisible }.compactMap(\.contentView)
                .flatMap(buttons(in:)).first { $0.title == title }
        }
        func isMarked(_ title: String) -> Bool {
            choice(title)?.superview?.subviews.contains { $0 is ApplicationTabChooser.IconTargetMarker } == true
        }
        let other = WorkspaceTabItem(id: UUID(), title: "Other app", selected: true, hasManagedWindow: true,
                                     applicationID: "other", lastUse: 9)
        var windows = [("First", 2), ("Recent", 7), ("Never used", nil)].map { title, use in
            WorkspaceTabItem(id: UUID(), title: title, selected: false, hasManagedWindow: true,
                             applicationID: "grouped", lastUse: use)
        }
        let tabs = chrome.setTabs([other] + windows)
        chrome.layoutSubtreeIfNeeded()
        func visible() -> [String] {
            zip(tabs, [other] + windows).filter { !$0.0.view.isHidden }.map(\.1.title)
        }
        if visible() != ["Other app", "Recent"] {
            failures.append("an app's icon did not stand for its most recently used window: \(visible())")
        }
        tabs[2].view.mouseEntered(with: event)
        if !chrome.isAppTabChooserShown || !isMarked("Recent") || isMarked("First") || isMarked("Never used") {
            failures.append("the chooser did not mark only the window that clicking the icon opens")
        }
        if choice("Recent")?.toolTip?.hasSuffix(L("アイコンのクリックで開きます")) != true
            || choice("First")?.toolTip != "First" {
            failures.append("the marked window's help did not say that the icon opens it: "
                + "\(String(describing: choice("Recent")?.toolTip))")
        }
        tabs[2].view.mouseExited(with: event)
        chrome.dismissAppTabChooser()
        windows[0].lastUse = 10
        chrome.updateTabs([other] + windows)
        if visible() != ["Other app", "First"] {
            failures.append("using another window of the app did not make the icon stand for it: \(visible())")
        }
        windows[2].selected = true
        chrome.updateTabs([other] + windows)
        if visible() != ["Other app", "Never used"] {
            failures.append("the app's selected window did not take precedence over recent ones: \(visible())")
        }
        tabs[0].view.mouseEntered(with: event)
        if choice("Other app") == nil || isMarked("Other app") {
            failures.append("a single window's chooser marked it as the icon's window")
        }
        tabs[0].view.mouseExited(with: event)
        chrome.dismissAppTabChooser()

        let medium = "A medium window name that fits"
        let long = String(repeating: "A very long window name keeps going ", count: 20) + "END"
        let sized = [medium, long].map {
            WorkspaceTabItem(id: UUID(), title: $0, selected: false, hasManagedWindow: true, applicationID: "sized")
        }
        let sizedTabs = chrome.setTabs(sized)
        chrome.layoutSubtreeIfNeeded()
        sizedTabs[0].view.mouseEntered(with: event)
        guard let mediumButton = choice(medium), let longButton = choice(long),
              let mediumTab = mediumButton.superview, let longTab = longButton.superview else {
            return failures + ["the sized app's windows were not offered"]
        }
        longButton.window?.contentView?.layoutSubtreeIfNeeded()
        let whole = mediumButton.intrinsicContentSize.width
        if mediumButton.frame.width + 0.5 < whole || mediumTab.frame.width > max(116, whole + 34) + 1
            || mediumTab.frame.height > 31 {
            failures.append("a name that fits was not shown whole on one line: \(mediumButton.frame) in "
                + "\(mediumTab.frame), name \(whole)")
        }
        let font = longButton.font ?? .systemFont(ofSize: 12)
        let threeLines = NSAttributedString(string: "A\nA\nA", attributes: [.font: font])
            .boundingRect(with: NSSize(width: 1000, height: 1000), options: [.usesLineFragmentOrigin, .usesFontLeading])
        if longTab.frame.width > 361 || longTab.frame.height > ceil(threeLines.height) + 9
            || longTab.frame.height < ceil(threeLines.height) {
            failures.append("a long name was not limited to a reasonable size: \(longTab.frame.size), "
                + "three lines \(threeLines.height)")
        }
        if longButton.toolTip != long || longButton.accessibilityTitle() != long {
            failures.append("a shortened name no longer offered its whole name")
        }
        if let bitmap = longButton.bitmapImageRepForCachingDisplay(in: longButton.bounds) {
            longButton.cacheDisplay(in: longButton.bounds, to: bitmap)
            let quarter = bitmap.pixelsHigh / 4
            for band in [0 ..< quarter, bitmap.pixelsHigh - quarter ..< bitmap.pixelsHigh] {
                let hasText = band.contains { y in
                    (0 ..< bitmap.pixelsWide).contains { x in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1 }
                }
                if !hasText { failures.append("a long name did not fill its tab's lines") }
            }
        } else {
            failures.append("could not inspect the long name's drawn text")
        }
        sizedTabs[0].view.mouseExited(with: event)
        return failures
    }

    /// In an app's chooser, a window's left and right commands reach only that app's windows listed beside it.
    private static func checkAppTabChooserSideRelease() -> [String] {
        let host = WorkspaceWindow(contentRect: NSRect(x: 100, y: 100, width: 900, height: 500),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        let chrome = WorkspaceChromeView(frame: .zero)
        chrome.tabPointerLocation = { .zero }
        host.contentView = chrome
        defer {
            chrome.dismissAppTabChooser()
            host.close()
        }
        chrome.groupsTabsByApp = true
        host.orderFrontRegardless()
        var failures: [String] = []
        let items = [
            ("Grouped first", "grouped"), ("Other first", "other"), ("Grouped middle", "grouped"),
            ("Other last", "other"), ("Grouped last", "grouped"),
        ].map { title, app in
            WorkspaceTabItem(id: UUID(), title: title, selected: false, hasManagedWindow: true, applicationID: app)
        }
        let ids = items.map(\.id)
        let tabs = chrome.setTabs(items)
        for (index, tab) in tabs.enumerated() { tab.select.tag = index }
        chrome.layoutSubtreeIfNeeded()
        var released: [TabReleaseRequest] = []
        chrome.onReleaseTabs = { released.append($0) }
        let rightClick = NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: host.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        )!
        func buttons(in view: NSView) -> [NSButton] {
            let children = view.subviews.flatMap(buttons(in:))
            return (view as? NSButton).map { [$0] + children } ?? children
        }
        func perform(_ title: String, in menu: NSMenu?) -> TabReleaseRequest? {
            guard let item = menu?.item(withTitle: L(title)), let action = item.action else { return nil }
            released.removeAll()
            _ = NSApp.sendAction(action, to: item.target, from: item)
            return released.first
        }
        guard let anchor = tabs.indices.first(where: {
            !tabs[$0].view.isHidden && items[$0].applicationID == "grouped"
        }) else { return ["the grouped app had no icon in the tab bar"] }
        tabs[anchor].view.mouseEntered(with: TabBarTrackingEvent())
        let chooserButtons = NSApp.windows.filter { $0 !== host && $0.isVisible }.compactMap(\.contentView)
            .flatMap(buttons(in:))
        guard chrome.isAppTabChooserShown, let middle = chooserButtons.first(where: { $0.title == "Grouped middle" })
        else { return ["the app's chooser did not list its middle window"] }
        let chooserMenu = middle.menu(for: rightClick)
        let expectations: [(String, [UUID], Bool)] = [
            ("右側のタブを解除", [ids[4]], false), ("左側のタブを解除", [ids[0]], false),
            ("右側のタブのウィンドウを閉じる", [ids[4]], true), ("左側のタブのウィンドウを閉じる", [ids[0]], true),
            ("他のタブをすべて解除", [ids[0], ids[1], ids[3], ids[4]], false),
        ]
        for (title, expected, closeWindows) in expectations
            where perform(title, in: chooserMenu) != TabReleaseRequest(ids: expected, closeWindows: closeWindows)
        {
            failures.append("the chooser's \(title) did not target the expected windows")
        }
        chrome.dismissAppTabChooser()
        // The icon's own menu in the tab bar keeps the tab bar's left and right.
        let barMenu = tabs[anchor].select.menu(for: rightClick)
        if perform("右側のタブを解除", in: barMenu)?.ids != Array(ids[(anchor + 1)...]) {
            failures.append("the app icon's menu limited its right side to the app's windows")
        }
        return failures
    }

    /// With the tab bar always shown, another application's window in front of the workspace's panes must not hide
    /// the app chooser that opens from the tab bar.
    private static func checkAppTabChooserAboveOtherApps() -> [String] {
        // At the top of the screen, as when the workspace fills it, the chooser opens over the panes.
        guard let visible = NSScreen.screens.first?.visibleFrame else { return ["no screen for the app chooser"] }
        let host = WorkspaceWindow(contentRect: NSRect(x: visible.minX + 100, y: visible.maxY - 500, width: 900,
                                                       height: 500),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        let chrome = WorkspaceChromeView(frame: .zero)
        var pointer = NSPoint.zero
        chrome.tabPointerLocation = { pointer }
        host.contentView = chrome
        defer {
            chrome.dismissAppTabChooser()
            host.close()
        }
        func pump(_ seconds: TimeInterval) {
            let deadline = Date(timeIntervalSinceNow: seconds)
            while Date() < deadline {
                if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.02),
                                               inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
            }
        }
        chrome.groupsTabsByApp = true
        var items = ["First", "Second"].map {
            WorkspaceTabItem(id: UUID(), title: $0, selected: false, hasManagedWindow: true, applicationID: "covered")
        }
        let tabs = chrome.setTabs(items)
        host.orderFrontRegardless()
        chrome.layoutSubtreeIfNeeded()
        pump(0.3)
        guard let tab = tabs.first(where: { !$0.view.isHidden }) else { return ["the covered app had no icon"] }
        let tabFrame = host.convertToScreen(tab.view.convert(tab.view.bounds, to: nil))
        pointer = NSPoint(x: tabFrame.midX, y: tabFrame.midY)
        // Another application's window over the panes, below the tab bar, like a managed window brought forward.
        let coverFrame = NSRect(x: host.frame.minX, y: host.frame.minY, width: host.frame.width,
                                height: tabFrame.minY - host.frame.minY - 2)
        guard let executable = Bundle.main.executableURL else { return ["the cover helper had no executable"] }
        let helper = Process()
        let helperInput = Pipe()
        let helperOutput = Pipe()
        helper.executableURL = executable
        helper.arguments = ["--cover-window-helper"]
            + [coverFrame.minX, coverFrame.minY, coverFrame.width, coverFrame.height].map { "\($0)" }
        helper.standardInput = helperInput
        helper.standardOutput = helperOutput
        do { try helper.run() } catch { return ["the cover helper failed to launch: \(error.localizedDescription)"] }
        defer {
            helper.terminate()
            helper.waitUntilExit()
        }
        let ready = String(decoding: helperOutput.fileHandleForReading.availableData, as: UTF8.self)
            .split(whereSeparator: \.isWhitespace)
        guard ready.first == "ready", let cover = ready.dropFirst().first.flatMap({ Int($0) }) else {
            return ["the cover helper did not show its window"]
        }
        // Other applications' windows, such as a running WindowDock's panels, may lie over the fixture, so compare
        // the fixture's windows by their place in the window server's front-to-back order.
        func stackIndex(_ number: Int) -> Int {
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            return list.firstIndex { $0[kCGWindowNumber as String] as? Int == number } ?? Int.max
        }
        pump(0.3)
        if stackIndex(cover) > stackIndex(host.windowNumber) {
            return ["the cover helper's window did not come in front of the workspace"]
        }
        tab.view.mouseEntered(with: TabBarTrackingEvent())
        pump(0.3)
        var failures: [String] = []
        func checkFront(_ label: String) {
            guard chrome.isAppTabChooserShown,
                  let chooser = NSApp.windows.first(where: {
                      $0 !== host && $0.isVisible && $0.frame.intersects(coverFrame)
                  })
            else {
                failures.append("\(label): the app chooser did not open over the panes")
                return
            }
            if stackIndex(chooser.windowNumber) > stackIndex(cover) {
                failures.append("\(label): another application's window hid the app chooser (level "
                    + "\(chooser.level.rawValue))")
            }
        }
        checkFront("opening")
        items[1].title = "Second, renamed while the chooser is open"
        chrome.updateTabs(items)
        pump(0.3)
        checkFront("updating")
        return failures
    }

    /// Child process for `checkAppTabChooserAboveOtherApps`: an inactive application's plain window.
    @MainActor
    private static func runCoverWindowHelper(_ app: NSApplication, arguments: [String]) {
        let values = arguments.prefix(4).compactMap { Double($0) }
        guard values.count == 4 else {
            fputs("cover window helper needs x y width height\n", stderr)
            exit(2)
        }
        app.setActivationPolicy(.accessory)
        let window = NSWindow(
            contentRect: NSRect(x: values[0], y: values[1], width: values[2], height: values[3]),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.backgroundColor = .systemTeal
        window.orderFrontRegardless()
        print("ready \(window.windowNumber)")
        fflush(stdout)
        DispatchQueue.global().async {
            while readLine() != nil {}
            exit(0)
        }
        withExtendedLifetime(window) { app.run() }
    }

    private static func checkAppTabGrouping() -> [String] {
        let host = WorkspaceWindow(contentRect: NSRect(x: 100, y: 100, width: 900, height: 500),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        let chrome = WorkspaceChromeView(frame: .zero)
        var pointerLocation = NSPoint.zero
        chrome.tabPointerLocation = { pointerLocation }
        host.contentView = chrome
        defer { host.close() }
        let icon = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let items = [
            WorkspaceTabItem(id: UUID(), title: "A", selected: false, hasManagedWindow: true,
                             applicationID: "app.one"),
            WorkspaceTabItem(id: UUID(), title: "Selected window", selected: true, hasManagedWindow: true,
                             applicationID: "app.one"),
            WorkspaceTabItem(id: UUID(), title: "Single window", icon: icon, selected: false, hasManagedWindow: true,
                             applicationID: "app.two"),
            WorkspaceTabItem(id: UUID(), title: "Pane group", selected: false, applicationID: "app.one",
                             paneGroup: true, combinedWindows: [("Pane group", nil)]),
            WorkspaceTabItem(id: UUID(), title: "Pinned", selected: false, tabPinned: true,
                             hasManagedWindow: true, applicationID: "app.one"),
        ]
        let tabs = chrome.setTabs(items)
        var failures: [String] = []
        func titleColorFailure(_ button: NSButton) -> String? {
            guard button.attributedTitle.length > 0 else { return "title was empty" }
            guard let cell = button.cell as? WorkspaceTabButtonCell else { return "tab button did not use its cell" }
            let title = cell.titleForDrawing(button.attributedTitle)
            let color = title.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            return color == .labelColor ? nil : "\(String(describing: color)) instead of labelColor"
        }
        if let failure = titleColorFailure(tabs[0].select) {
            failures.append("regular tab text did not use the primary label color: \(failure)")
        }
        chrome.groupsTabsByApp = true
        chrome.layoutSubtreeIfNeeded()
        if tabs.map(\.id) != items.map(\.id) {
            failures.append("grouping apps changed the underlying tab order")
        }
        if !tabs[0].view.isHidden || tabs[1].view.isHidden || tabs[2].view.isHidden
            || tabs[3].view.isHidden || tabs[4].view.isHidden {
            failures.append("grouping apps did not keep one visible representative per app")
        }
        if tabs.filter({ !$0.view.isHidden }).count != 4 {
            failures.append("grouped tabs still occupied space in the strip")
        }
        if tabs.contains(where: { $0.select.title != "" }) {
            failures.append("grouped app mode still showed window names on tabs")
        }
        let targetWidth = tabs[2].select.frame.width
        let pinnedWidth = tabs[4].view.frame.width
        host.setContentSize(NSSize(width: 1200, height: 500))
        chrome.layoutSubtreeIfNeeded()
        if abs(tabs[2].select.frame.width - targetWidth - 100) > 1 || tabs[4].view.frame.width != pinnedWidth {
            failures.append("three regular app-icon slots did not share the extra 300 points of bar width")
        }
        host.orderFrontRegardless()
        var selectedTab: UUID?
        chrome.onSelectTab = { selectedTab = $0 }
        var previewRequests: [UUID] = []
        chrome.onTabHover = { id, entered in if entered { previewRequests.append(id) } }
        func buttons(in view: NSView) -> [NSButton] {
            let children = view.subviews.flatMap(buttons(in:))
            return (view as? NSButton).map { [$0] + children } ?? children
        }
        func choice(_ title: String) -> NSButton? {
            NSApp.windows.filter { $0 !== host && $0.isVisible }.compactMap(\.contentView)
                .flatMap(buttons(in:)).first { $0.title == title }
        }
        func hover(_ button: NSButton, in window: NSWindow) {
            window.contentView?.layoutSubtreeIfNeeded()
            let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
            pointerLocation = NSPoint(x: frame.midX, y: frame.midY)
        }
        /// A choice is as wide as its whole name (and close button), but no wider unless the name is very short; a name
        /// too long for the chooser's maximum width wraps at that width instead.
        func sizingFailure(_ title: String) -> String? {
            guard let named = choice(title), let tab = named.superview else { return "\(title) was not offered" }
            named.window?.contentView?.layoutSubtreeIfNeeded()
            let whole = named.intrinsicContentSize.width
            if whole + 34 > 360 {
                if abs(tab.frame.width - 360) > 1 || tab.frame.height <= 30 {
                    return "\(title) did not wrap at the maximum width: \(tab.frame)"
                }
            } else if named.frame.width + 0.5 < whole || tab.frame.width > max(116, whole + 34) + 1 {
                return "\(title) was not sized to its whole name: \(named.frame.width) of \(whole) "
                    + "in \(tab.frame.width)"
            }
            return nil
        }
        func compactLayoutFailure(_ items: [WorkspaceTabItem]) -> String? {
            let tabs = items.compactMap { choice($0.title)?.superview }
            guard tabs.count == items.count, let content = tabs.first?.superview else {
                return "missing expanded tabs"
            }
            content.window?.contentView?.layoutSubtreeIfNeeded()
            var rows: [[NSRect]] = []
            for tab in tabs {
                if let row = rows.firstIndex(where: { abs($0[0].midY - tab.frame.midY) < 1 }) {
                    rows[row].append(tab.frame)
                } else {
                    rows.append([tab.frame])
                }
            }
            let spans = rows.map { row in row.dropFirst().reduce(row[0]) { $0.union($1) } }
            if let row = spans.first(where: { abs($0.midX - content.bounds.midX) > 1 }) {
                return "a short row was not centered: \(row) in \(content.bounds)"
            }
            let footer = buttons(in: content).first { $0.accessibilityLabel() == L("次のページ") }?.superview
            let width = max(spans.map(\.width).max() ?? 0, footer?.fittingSize.width ?? 0) + 16
            let height = (spans.map(\.maxY).max() ?? 0) + 8 + (footer?.frame.height ?? 0)
            if content.bounds.width > width + 1 || content.bounds.height > height + 1 {
                return "unused space remained: \(content.bounds.size), needed \(width) × \(height)"
            }
            return nil
        }
        func closePositionFailure(_ close: NSButton) -> String? {
            guard let tab = close.superview,
                  let select = buttons(in: tab).first(where: { $0 !== close }) else {
                return "missing expanded tab controls"
            }
            tab.layoutSubtreeIfNeeded()
            if abs(close.frame.maxX - (tab.bounds.maxX - 7)) > 1 || close.frame.minX < select.frame.maxX {
                return "close \(close.frame), title \(select.frame), tab \(tab.bounds)"
            }
            return nil
        }
        let event = TabBarTrackingEvent()
        tabs[1].view.mouseEntered(with: event)
        if !previewRequests.isEmpty {
            failures.append("hovering an app chooser icon requested a window hover preview")
        }
        if let button = choice(items[0].title), let popoverWindow = button.window {
            if let failure = titleColorFailure(button) {
                failures.append("expanded tab text did not use the primary label color: \(failure)")
            }
            failures += [items[0].title, items[1].title].compactMap(sizingFailure)
            if let failure = compactLayoutFailure(Array(items.prefix(2))) {
                failures.append("a small app chooser was not compact: \(failure)")
            }
            let firstChoice = button.superview
            let initialColor = firstChoice?.layer?.backgroundColor
            hover(button, in: popoverWindow)
            let placed = popoverWindow.convertToScreen(button.convert(button.bounds, to: nil))
            tabs[1].view.mouseExited(with: event)
            chrome.updateTabs(items)
            RunLoop.main.run(until: Date().addingTimeInterval(0.45))
            if choice(items[0].title) == nil {
                failures.append("the chooser disappeared after leaving the icon for a choice during a tab refresh: "
                    + "button \(placed), pointer \(pointerLocation), popover \(popoverWindow.frame)")
            }
            if previewRequests != [items[0].id] || !chrome.isPointerOverTab(items[0].id) {
                failures.append("hovering a named choice did not target its window for preview: "
                    + "button \(placed), pointer \(pointerLocation), requests \(previewRequests)")
            }
            if firstChoice?.layer?.backgroundColor == initialColor {
                failures.append("the expanded tab did not highlight under the pointer")
            }
            var released: TabReleaseRequest?
            chrome.onReleaseTabs = { released = $0 }
            if let close = firstChoice.flatMap({ buttons(in: $0).first { $0.title == "×" && !$0.isHidden } }) {
                if let failure = closePositionFailure(close) {
                    failures.append("the hovered expanded tab's close button was not on its right edge: \(failure)")
                }
                hover(close, in: popoverWindow)
                let closePointer = pointerLocation
                let closeFrame = popoverWindow.convertToScreen(close.convert(close.bounds, to: nil))
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                if close.isHidden {
                    failures.append("the expanded tab's close button vanished under the pointer: "
                        + "\(closePointer) -> \(pointerLocation), close \(closeFrame), "
                        + "popover \(popoverWindow.frame)")
                }
                close.performClick(nil)
                if released != TabReleaseRequest(ids: [items[0].id], closeWindows: false) || selectedTab != nil {
                    failures.append("the expanded tab's close button did not release just its own window")
                }
                chrome.closesWindowsOnRelease = true
                chrome.updateTabs(items)
                if let updatedChoice = choice(items[0].title)?.superview {
                    buttons(in: updatedChoice).first { $0.title == "×" }?.performClick(nil)
                }
                if released != TabReleaseRequest(ids: [items[0].id], closeWindows: true) {
                    failures.append("the expanded tab's close button ignored the close-window setting")
                }
                chrome.showsCloseButtonOnActiveTab = true
                if let row = choice(items[0].title)?.window?.contentView {
                    let shownCloseButtons = buttons(in: row).filter { $0.title == "×" && !$0.isHidden }
                    if shownCloseButtons.count != 1
                        || shownCloseButtons.first?.cell?.representedObject as? UUID != items[1].id {
                        failures.append("the expanded tabs ignored the selected-tab-only close button setting")
                    }
                    for close in shownCloseButtons {
                        if let failure = closePositionFailure(close) {
                            failures
                                .append(
                                    "the selected expanded tab's close button was not on its right edge: \(failure)"
                                )
                        }
                    }
                }
                chrome.showsCloseButtonOnActiveTab = false
                chrome.closesWindowsOnRelease = false
                if !chrome.isAppTabChooserShown { tabs[1].view.mouseEntered(with: event) }
            } else {
                failures.append("the hovered expanded tab did not show a close button")
            }
            choice(items[0].title)?.performClick(nil)
            if selectedTab != items[0].id {
                failures.append("choosing a window from the app popover did not select its tab")
            }
        } else {
            failures.append("hovering a grouped app did not show its window choices")
        }
        previewRequests.removeAll()
        tabs[2].view.mouseEntered(with: event)
        if let failure = compactLayoutFailure([items[2]]) {
            failures.append("a single-window chooser was not compact: \(failure)")
        }
        func checkExpandedIcon(opacity: CGFloat, underlaid: Bool) {
            guard let button = choice(items[2].title) else {
                failures.append("changing icon style dismissed the chooser")
                return
            }
            button.window?.contentView?.layoutSubtreeIfNeeded()
            let image = NSImage(size: button.bounds.size, flipped: button.isFlipped) { rect in
                button.cell?.draw(withFrame: rect, in: button)
                return true
            }
            guard let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data) else {
                failures.append("could not render the expanded tab's icon")
                return
            }
            let scale = CGFloat(bitmap.pixelsWide) / button.bounds.width
            var iconAlpha: CGFloat = 0
            var nameStart = button.bounds.width
            for x in 0 ..< bitmap.pixelsWide {
                for y in 0 ..< bitmap.pixelsHigh {
                    guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if pixel.redComponent - pixel.greenComponent > 0.8 {
                        iconAlpha = max(iconAlpha, pixel.alphaComponent)
                    } else if abs(pixel.redComponent - pixel.greenComponent) < 0.2, pixel.alphaComponent > 0.35 {
                        nameStart = min(nameStart, CGFloat(x) / scale)
                    }
                }
            }
            if abs(iconAlpha - opacity) > 0.04 || nameStart >= button.bounds.width
                || (underlaid ? nameStart > 5 : nameStart < 16) {
                failures.append("expanded icon at \(opacity) (underlaid \(underlaid)): "
                    + "rendered alpha \(iconAlpha), name starts at \(nameStart)pt")
            }
        }
        chrome.underlaysTabIcons = true
        chrome.underlaidTabIconOpacity = 0.2
        checkExpandedIcon(opacity: 0.2, underlaid: true)
        chrome.underlaidTabIconOpacity = 0.7
        checkExpandedIcon(opacity: 0.7, underlaid: true)
        chrome.dismissAppTabChooser()
        tabs[2].view.mouseEntered(with: event)
        checkExpandedIcon(opacity: 0.7, underlaid: true)
        if tabs[2].select.imagePosition != .imageOnly {
            failures.append("underlaying expanded icons changed the collapsed app icon")
        }
        chrome.underlaysTabIcons = false
        checkExpandedIcon(opacity: 1, underlaid: false)
        choice("Single window")?.performClick(nil)
        if selectedTab != items[2].id {
            failures.append("hovering a single-window app did not offer its window by name")
        }
        if !previewRequests.isEmpty {
            failures.append("hovering an app chooser icon requested a window hover preview")
        }
        chrome.groupsTabsByApp = false
        chrome.layoutSubtreeIfNeeded()
        if tabs.contains(where: { $0.view.isHidden }) || tabs[0].select.title != items[0].title {
            failures.append("turning app grouping off did not restore individual tabs and names")
        }
        previewRequests.removeAll()
        tabs[2].view.mouseExited(with: event)
        tabs[2].view.mouseEntered(with: event)
        if previewRequests != [items[2].id] {
            failures.append("turning app grouping off did not restore normal preview requests")
        }
        tabs[2].view.mouseExited(with: event)

        guard let screen = host.screen?.visibleFrame else { return failures + ["no screen for right-edge chooser"] }
        host.setFrameOrigin(NSPoint(x: screen.maxX - host.frame.width, y: screen.midY - host.frame.height / 2))
        chrome.groupsTabsByApp = true
        let neighbors = (1 ... 5).map {
            WorkspaceTabItem(id: UUID(), title: "Neighbor \($0)", selected: false, hasManagedWindow: true,
                             applicationID: "neighbor.\($0)")
        }
        let longTitle = "A long window name that a fixed tab width used to cut off — report.txt"
        let choices = (1 ... 7).map {
            WorkspaceTabItem(id: UUID(), title: $0 == 4 ? longTitle : "Choice \($0)", selected: $0 == 1,
                             hasManagedWindow: true, applicationID: "rightmost")
        }
        let edgeTabs = chrome.setTabs(neighbors + choices)
        chrome.layoutSubtreeIfNeeded()
        edgeTabs[neighbors.count].view.mouseEntered(with: event)
        /// Every choice lies wholly on screen in tab order, reading rows from the top, with none scrolled away.
        func wrapFailure(_ items: [WorkspaceTabItem], rows expectedRows: ClosedRange<Int>) -> String? {
            let buttons = items.compactMap { choice($0.title) }
            guard buttons.count == items.count, let popover = buttons.first?.window else {
                return "\(items.count - buttons.count) of \(items.count) choices were not offered"
            }
            popover.contentView?.layoutSubtreeIfNeeded()
            let frames = buttons.map { popover.convertToScreen($0.convert($0.bounds, to: nil)) }
            if let hidden = zip(buttons, frames).first(where: { button, frame in
                !screen.contains(frame) || !button.visibleRect.contains(button.bounds)
                    || !chrome.isPointerOverTab(button.cell?.representedObject as? UUID ?? UUID(),
                                                at: NSPoint(x: frame.midX, y: frame.midY))
            }) {
                return "\(hidden.0.title) was clipped at \(hidden.1) (visible \(hidden.0.visibleRect)) "
                    + "in \(popover.frame) on \(screen)"
            }
            let rows = frames.reduce(into: [CGFloat]()) { rows, frame in
                if !rows.contains(where: { abs($0 - frame.midY) < 1 }) { rows.append(frame.midY) }
            }
            let order = zip(buttons, frames).sorted { lhs, rhs in
                abs(lhs.1.midY - rhs.1.midY) >= 1 ? lhs.1.midY > rhs.1.midY : lhs.1.minX < rhs.1.minX
            }.map(\.0.title)
            if !expectedRows.contains(rows.count) || order != items.map(\.title) {
                return "\(rows.count) rows in order \(order)"
            }
            return compactLayoutFailure(items)
        }
        if let failure = wrapFailure(choices, rows: 1 ... 1) ?? sizingFailure(longTitle) {
            failures.append("the rightmost app did not show all its window names: \(failure)")
        }
        chrome.dismissAppTabChooser()
        let manyChoices = (1 ... 25).map {
            WorkspaceTabItem(id: UUID(), title: "Overflow \($0)", selected: $0 == 1, hasManagedWindow: true,
                             applicationID: "rightmost")
        }
        let overflowTabs = chrome.setTabs(neighbors + manyChoices)
        chrome.layoutSubtreeIfNeeded()
        overflowTabs[neighbors.count].view.mouseEntered(with: event)
        if let failure = wrapFailure(manyChoices, rows: 2 ... 25) {
            failures.append("a crowded app's window names did not wrap onto more rows: \(failure)")
        }
        chrome.dismissAppTabChooser()
        let wrappedNames = [
            String(repeating: "長いウィンドウ名の全文を表示する ", count: 25) + "END",
            String(repeating: "UnbrokenWindowTitle", count: 35) + "END",
        ].map {
            WorkspaceTabItem(
                id: UUID(),
                title: $0,
                icon: NSImage(systemSymbolName: "doc", accessibilityDescription: nil),
                selected: false,
                hasManagedWindow: true,
                applicationID: "rightmost"
            )
        }
        let wrappedTabs = chrome.setTabs(neighbors + wrappedNames)
        chrome.layoutSubtreeIfNeeded()
        wrappedTabs[neighbors.count].view.mouseEntered(with: event)
        if let failure = wrapFailure(wrappedNames, rows: 1 ... 2) {
            failures.append("multiline window names did not remain on screen: \(failure)")
        }
        for item in wrappedNames {
            guard let button = choice(item.title), let cell = button.cell, let tab = button.superview else {
                failures.append("a multiline window name was not offered")
                continue
            }
            if !cell.wraps || cell.usesSingleLineMode
                || ![NSLineBreakMode.byWordWrapping, .byCharWrapping].contains(button.lineBreakMode)
                || button.frame.height <= 30 || tab.frame.width > 361 {
                failures.append("a screen-wide title did not wrap within the chooser's maximum width: "
                    + "button \(button.frame), tab \(tab.frame)")
            }
            if let bitmap = button.bitmapImageRepForCachingDisplay(in: button.bounds) {
                button.cacheDisplay(in: button.bounds, to: bitmap)
                let quarter = bitmap.pixelsHigh / 4
                for band in [0 ..< quarter, bitmap.pixelsHigh - quarter ..< bitmap.pixelsHigh] {
                    let hasText = band.contains { y in
                        (0 ..< bitmap.pixelsWide).contains { x in
                            (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1
                        }
                    }
                    if !hasText {
                        failures.append("a wrapped title drew only one line instead of its full name")
                    }
                }
            } else {
                failures.append("could not inspect the wrapped title's drawn text")
            }
        }
        chrome.dismissAppTabChooser()
        let columns = max(1, Int((screen.width - 44) / 120))
        let rows = max(2, Int((screen.height * 0.75 - 16) / 34))
        let tallChoices = (1 ... columns * rows).map {
            WorkspaceTabItem(id: UUID(), title: "Tab \($0)", selected: $0 == 1, hasManagedWindow: true,
                             applicationID: "rightmost")
        }
        let tallTabs = chrome.setTabs(neighbors + tallChoices)
        chrome.layoutSubtreeIfNeeded()
        let anchor = tallTabs[neighbors.count].view
        let anchorFrame = host.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        host.setFrameOrigin(NSPoint(x: host.frame.minX, y: host.frame.minY + screen.midY - anchorFrame.midY))
        anchor.mouseEntered(with: event)
        if let failure = wrapFailure(tallChoices, rows: rows ... rows) {
            failures.append("the chooser scrolled instead of using the screen's available height: \(failure)")
        }
        chrome.dismissAppTabChooser()
        let pageRows = max(1, Int((screen.height - 82) / 34))
        var pagedChoices = (1 ... columns * pageRows * 2 + 1).map {
            WorkspaceTabItem(id: UUID(), title: "Page tab \($0)", selected: $0 == 1, hasManagedWindow: true,
                             applicationID: "rightmost")
        }
        let pagedTabs = chrome.setTabs(neighbors + pagedChoices)
        chrome.layoutSubtreeIfNeeded()
        pagedTabs[neighbors.count].view.mouseEntered(with: event)
        var visited: [UUID] = []
        var lastPage: [WorkspaceTabItem] = []
        for page in 0 ..< pagedChoices.count {
            let shown = pagedChoices.filter { choice($0.title) != nil }
            guard let first = shown.first, let root = choice(first.title)?.window?.contentView else {
                failures.append("a crowded chooser page offered no windows")
                break
            }
            if let failure = wrapFailure(shown, rows: 1 ... shown.count) {
                failures.append("a chooser page clipped its windows: \(failure)")
                break
            }
            visited += shown.map(\.id)
            if page == 1 {
                pagedChoices[0].title = "Changed title"
                chrome.updateTabs(neighbors + pagedChoices)
                if choice(first.title) == nil {
                    failures.append("refreshing tabs reset the chooser to another page")
                }
            }
            guard let next = buttons(in: root).first(where: { $0.accessibilityLabel() == L("次のページ") }) else {
                failures.append("a chooser taller than the screen did not offer page navigation")
                break
            }
            if !next.isEnabled {
                lastPage = shown
                break
            }
            next.performClick(nil)
        }
        if visited != pagedChoices.map(\.id) {
            failures
                .append(
                    "paging through the chooser lost or duplicated windows: \(visited.count) of \(pagedChoices.count)"
                )
        }
        if let last = lastPage.last, let root = choice(last.title)?.window?.contentView,
           let previous = buttons(in: root).first(where: { $0.accessibilityLabel() == L("前のページ") }) {
            previous.performClick(nil)
            if let next = buttons(in: root).first(where: { $0.accessibilityLabel() == L("次のページ") }),
               let popover = next.window {
                popover.contentView?.layoutSubtreeIfNeeded()
                let navigationFrame = popover.convertToScreen(next.convert(next.bounds, to: nil))
                next.performClick(nil)
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                popover.contentView?.layoutSubtreeIfNeeded()
                if let next = buttons(in: root).first(where: { $0.accessibilityLabel() == L("次のページ") }) {
                    let resized = popover.convertToScreen(next.convert(next.bounds, to: nil))
                    if abs(resized.midX - navigationFrame.midX) > 1 || abs(resized.midY - navigationFrame.midY) > 1
                        || !screen.contains(popover.frame) {
                        failures.append("shrinking a chooser page moved the clicked navigation control: "
                            + "\(navigationFrame) -> \(resized), popover \(popover.frame)")
                    }
                } else {
                    failures.append("the last chooser page lost its navigation controls")
                }
            }
        }
        if let last = lastPage.last, let button = choice(last.title), let popover = button.window {
            let frame = popover.convertToScreen(button.convert(button.bounds, to: nil))
            if !chrome.isPointerOverTab(last.id, at: NSPoint(x: frame.midX, y: frame.midY)) {
                failures.append("a later page did not target its own window for hover")
            }
            button.performClick(nil)
            if selectedTab != last.id || chrome.isAppTabChooserShown {
                failures.append("selecting a window on the last page did not activate it and close the chooser")
            }
        }
        chrome.dismissAppTabChooser()
        var statusItems = [
            WorkspaceTabItem(id: UUID(), title: "Audio window", selected: false, hasManagedWindow: true,
                             applicationID: "status"),
            WorkspaceTabItem(id: UUID(), title: "Silent selected window", selected: true, hasManagedWindow: true,
                             applicationID: "status"),
        ]
        let statusTabs = chrome.setTabs(statusItems)
        for (index, tab) in statusTabs.enumerated() { tab.select.tag = index }
        chrome.layoutSubtreeIfNeeded()
        statusTabs[1].view.mouseEntered(with: event)
        if !(choice(statusItems[0].title) is WorkspaceTabButton) {
            failures.append("expanded choices did not use the standard tab control")
        }
        statusItems[0].playingAudio = true
        statusItems[0].onOtherSpace = true
        statusItems[0].shortcutNumber = 1
        chrome.updateTabs(statusItems)
        if let button = choice(statusItems[0].title) as? WorkspaceTabButton {
            button.window?.contentView?.layoutSubtreeIfNeeded()
            if button.audioIndicator?.isHidden != false || button.otherSpaceIndicator?.isHidden != false
                || button.shortcutNumberBadge?.isHidden != false {
                failures.append("expanded tabs did not update their speaker, Space and shortcut indicators")
            }
            var renamed: UUID?
            chrome.onRenameTab = { renamed = $0 }
            let menu = button.menu(for: event)
            menu?.update()
            if let rename = menu?.items.first(where: { $0.title == L("タブ名を変更…") }), let action = rename.action {
                NSApp.sendAction(action, to: rename.target, from: rename)
            }
            if renamed != statusItems[0].id
                || menu?.items.contains(where: { $0.title == L("配置を入れ替え") }) != true
                || menu?.items.contains(where: { $0.title == L("タブを固定") }) != true {
                failures.append("an expanded tab did not offer its normal window commands")
            }
            if let menu {
                let savedPointer = pointerLocation
                pointerLocation = NSPoint(x: 4, y: 4)
                chrome.menuWillOpen(menu)
                RunLoop.main.run(until: Date().addingTimeInterval(0.35))
                if !chrome.isAppTabChooserShown {
                    failures.append("the expanded chooser closed while its context menu was being used")
                }
                chrome.menuDidClose(menu)
                pointerLocation = savedPointer
            }
        } else {
            failures.append("the playing expanded tab had no speaker control")
        }
        if !statusTabs[1].select.showsAudioIndicator {
            failures.append("a collapsed app icon hid playback in a non-representative window")
        }
        statusItems[0].playingAudio = false
        statusItems[0].onOtherSpace = false
        statusItems[0].shortcutNumber = nil
        chrome.updateTabs(statusItems)
        if let button = choice(statusItems[0].title) as? WorkspaceTabButton {
            if button.audioIndicator?.isHidden == false || button.otherSpaceIndicator?.isHidden == false
                || button.shortcutNumberBadge?.isHidden == false || statusTabs[1].select.showsAudioIndicator {
                failures.append("expanded or collapsed tab indicators remained after their state cleared")
            }
        }
        chrome.dismissAppTabChooser()
        let combinedItems = [
            WorkspaceTabItem(id: UUID(), title: "Ordinary app window", selected: false, hasManagedWindow: true,
                             applicationID: "app.one"),
            WorkspaceTabItem(id: UUID(), title: "Layout A", selected: false, applicationID: "app.one",
                             paneGroup: true, combinedWindows: [("Editor", nil), ("Browser", nil)]),
            WorkspaceTabItem(id: UUID(), title: "Layout B", selected: true, applicationID: "app.two",
                             paneGroup: true, combinedWindows: [("Terminal", nil), ("Notes", nil)]),
        ]
        let combinedTabs = chrome.setTabs(combinedItems)
        for (index, tab) in combinedTabs.enumerated() { tab.select.tag = index }
        chrome.layoutSubtreeIfNeeded()
        if combinedTabs[0].view.isHidden || !combinedTabs[1].view.isHidden || combinedTabs[2].view.isHidden {
            failures.append("combined layouts did not share their own icon, separate from app icons")
        }
        combinedTabs[2].view.mouseEntered(with: event)
        if let button = choice(combinedItems[1].title) as? WorkspaceTabButton {
            if button.menu(for: event)?.items.contains(where: { $0.title == L("タブのまとめを解除") }) != true {
                failures.append("an expanded combined layout lost its ungroup command")
            }
            var removed: TabReleaseRequest?
            chrome.onReleaseTabs = { removed = $0 }
            if let tab = button.superview {
                buttons(in: tab).first { $0.title == "×" }?.performClick(nil)
            }
            if removed?.ids != [combinedItems[1].id] {
                failures.append("the combined choice's close button did not target the whole layout")
            }
            button.performClick(nil)
            if selectedTab != combinedItems[1].id {
                failures.append("the combined chooser did not select the whole layout")
            }
        } else {
            failures.append("the combined icon did not expand its layouts as individual choices")
        }
        chrome.clearTabs()
        return failures
    }

    /// By default, app colors follow each application's icon, including for a combined tab and a tab without an
    /// icon whose application has another; a colorless icon takes a palette color. The distinct style uses only the
    /// palette.
    @MainActor
    private static func checkTabIconColors(_ chrome: WorkspaceChromeView) -> [String] {
        func icon(_ color: NSColor) -> NSImage {
            NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
                color.setFill()
                rect.fill()
                return true
            }
        }
        let green = NSColor(srgbRed: 0.2, green: 0.75, blue: 0.3, alpha: 1)
        let orange = NSColor(srgbRed: 1, green: 0.55, blue: 0, alpha: 1)
        let items = [
            WorkspaceTabItem(id: UUID(), title: "Orange A", selected: false, applicationID: "icon.orange"),
            WorkspaceTabItem(id: UUID(), title: "Green", icon: icon(green), selected: true,
                             applicationID: "icon.green"),
            WorkspaceTabItem(id: UUID(), title: "Orange B", icon: icon(orange), selected: false,
                             applicationID: "icon.orange"),
            WorkspaceTabItem(id: UUID(), title: "Gray", icon: icon(NSColor(white: 0.5, alpha: 1)), selected: false,
                             applicationID: "icon.gray"),
            WorkspaceTabItem(id: UUID(), title: CombinedTabTitle.joined(["Green C", "Green D"]), selected: false,
                             applicationID: "icon.green", paneGroup: true,
                             combinedWindows: [("Green C", icon(green)), ("Green D", icon(green))]),
        ]
        let tabs = chrome.setTabs(items)
        chrome.colorsTabsByApp = true
        defer { chrome.colorsTabsByApp = false }
        var failures: [String] = []
        if chrome.tabAppColorStyle != .icon {
            failures.append("app colors did not follow the app icons by default")
        }
        func hue(_ color: NSColor?) -> CGFloat? { color?.usingColorSpace(.sRGB)?.hueComponent }
        func near(_ color: NSColor?, _ expected: NSColor) -> Bool {
            guard let actual = hue(color), let target = hue(expected) else { return false }
            return min(abs(actual - target), 1 - abs(actual - target)) < 0.02
        }
        let colors = tabs.map(\.view.appColor)
        if !near(colors[1], green) || !near(colors[2], orange) || colors[0] != colors[2] || colors[4] != colors[1] {
            failures.append("app colors did not follow the app icons for every tab of each app: \(colors)")
        }
        if !WorkspaceChromeView.appColors.contains(where: { $0 == colors[3] }) {
            failures.append("a colorless app icon did not take a palette color: \(String(describing: colors[3]))")
        }
        chrome.tabAppColorStyle = .distinct
        let distinct = tabs.map(\.view.appColor)
        if !distinct.allSatisfy({ color in WorkspaceChromeView.appColors.contains { $0 == color } })
            || Set(distinct.compactMap { $0 }).count != 3 || distinct[0] != distinct[2] || distinct[4] != distinct[1] {
            failures.append("the distinct app color style did not use distinct palette colors: \(distinct)")
        }
        chrome.tabAppColorStyle = .icon
        if tabs.map(\.view.appColor) != colors {
            failures.append("switching back to icon colors did not restore them")
        }
        return failures
    }

    /// The underlaid icon opacity menu checks the default, remembers and reports each choice, and falls back to the
    /// default for an unknown stored value.
    @MainActor
    private static func checkUnderlaidTabIconOpacitySettings() -> [String] {
        let suite = "WindowDockUnderlaidIconOpacitySmoke-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return ["could not create isolated settings"] }
        defer { defaults.removePersistentDomain(forName: suite) }
        var failures: [String] = []
        let settings = UnderlaidTabIconOpacitySettings(defaults: defaults)
        var reported: [CGFloat] = []
        settings.onChange = { reported.append($0) }
        let levels = UnderlaidTabIconOpacitySettings.levels
        let defaultLevel = UnderlaidTabIconOpacitySettings.defaultLevel
        if settings.opacity != defaultLevel {
            failures.append("the underlaid icon opacity did not start at its default: \(settings.opacity)")
        }
        let menu = settings.menu()
        if menu.items.count != levels.count || menu.items.map(\.state) != levels.map({
            $0 == defaultLevel ? NSControl.StateValue.on : .off
        }) {
            failures.append("the underlaid icon opacity menu did not list every level with the default checked")
        }
        for (index, level) in levels.enumerated() where menu.items.indices.contains(index) {
            let item = menu.items[index]
            if let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
            let states = settings.menu().items.map(\.state)
            if UnderlaidTabIconOpacitySettings(defaults: defaults).opacity != level || reported.last != level
                || states != states.indices.map({ $0 == index ? NSControl.StateValue.on : .off })
            {
                failures.append("the underlaid icon opacity \(item.title) was not remembered, checked, or reported")
            }
        }
        defaults.set(55, forKey: "underlaidTabIconOpacity")
        if UnderlaidTabIconOpacitySettings(defaults: defaults).opacity != defaultLevel {
            failures.append("an unknown stored underlaid icon opacity did not fall back to the default")
        }
        return failures
    }

    @MainActor
    static func main() {
        if let index = CommandLine.arguments.firstIndex(of: "--file-drag-helper") {
            runFileDragHelper(NSApplication.shared, arguments: Array(CommandLine.arguments[(index + 1)...]))
            return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--cover-window-helper") {
            runCoverWindowHelper(NSApplication.shared, arguments: Array(CommandLine.arguments[(index + 1)...]))
            return
        }
        let hoverOnly = CommandLine.arguments.contains("--hover-help-only")
        if hoverOnly {
            UserDefaults.standard
                .setVolatileDomain(["NSInitialToolTipDelay": 100], forName: UserDefaults.argumentDomain) }
        let app = NSApplication.shared
        if CommandLine.arguments.contains("--new-tab-only") {
            app.setActivationPolicy(.prohibited)
            Task {
                let failures = await checkLauncherGrid()
                for failure in failures { fputs("FAIL: \(failure)\n", stderr) }
                if failures.isEmpty {
                    print("PASS: installed apps grid, launching one or several apps, registering automatic adds, "
                        + "and Dock menus")
                }
                exit(failures.isEmpty ? 0 : 1)
            }
            app.run()
            return
        }
        app.setActivationPolicy(hoverOnly ? .prohibited : .accessory)
        if CommandLine.arguments.contains("--tab-title-only") {
            let failures = checkTabStripFeedback() + checkCommonTabTitlePrefixes() + checkCloseSlotsAndWrapping()
                + checkTabIconStyles() + checkUnderlaidTabIconOpacitySettings() + checkTabAppColors() + checkTabPanda()
                + checkAppTabGrouping() + checkAppTabRecentWindowAndChoiceSize() + checkAppTabChooserSideRelease()
                + checkAppTabChooserAboveOtherApps()
            for failure in failures { fputs("FAIL: \(failure)\n", stderr) }
            if failures.isEmpty {
                print("PASS: adaptive title prefixes, fades, hover/active close modes, stable tab slots, "
                    + "tab panda, app icon grouping and tab restoration, app choosers in front of other apps' windows, "
                    + "underlaid icons with selectable opacity, hidden icons and app colors from icons or a palette")
            }
            exit(failures.isEmpty ? 0 : 1)
        }
        if CommandLine.arguments.contains("--tab-bar-reveal-delay-only") {
            app.finishLaunching()
            let controller = WorkspaceController(name: "Tab bar reveal delay smoke")
            defer {
                controller.quitting = true
                controller.window.orderOut(nil)
            }
            controller.window.orderFrontRegardless()
            controller.setAutoHideTabs(true)
            let edge = NSPoint(x: controller.autoHideHoverFrame.midX, y: controller.autoHideHoverFrame.midY)
            let outside = NSPoint(x: controller.window.frame.maxX + 80, y: controller.window.frame.maxY - 2)
            let failures = checkTabBarHideDelay(controller, edge: edge, outside: outside)
            for failure in failures { fputs("FAIL: \(failure)\n", stderr) }
            if failures.isEmpty { print("PASS: auto-hidden tab bar reveal and hide delay settings") }
            exit(failures.isEmpty ? 0 : 1)
        }
        if CommandLine.arguments.contains("--vertical-tab-width-only") {
            app.finishLaunching()
            let suiteName = "WindowDockVerticalTabWidthSmoke.\(UUID().uuidString)"
            guard let defaults = UserDefaults(suiteName: suiteName) else {
                fputs("FAIL: could not create isolated defaults for vertical tab width\n", stderr)
                exit(1)
            }
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let settings = VerticalTabBarWidthSettings(defaults: defaults)
            var failures: [String] = []
            if settings.points != CGFloat(VerticalTabBarWidthSettings.defaultWidth) {
                failures.append("vertical tab width did not use its default")
            }
            if !settings.setPoints(240) || settings.points != 240 {
                failures.append("vertical tab width setting did not persist")
            }
            if settings.setPoints(119) || settings.setPoints(361) || settings.points != 240 {
                failures.append("vertical tab width accepted a value outside its range")
            }
            let controller = WorkspaceController(name: "Vertical tab width smoke")
            defer {
                controller.quitting = true
                controller.window.orderOut(nil)
            }
            controller.setTabBarPosition(.left)
            controller.setVerticalTabBarWidth(settings.points)
            if controller.verticalTabBarWidth != 240 {
                failures.append("vertical tab bar did not apply the configured width")
            }
            for failure in failures { fputs("FAIL: \(failure)\n", stderr) }
            if failures.isEmpty { print("PASS: vertical tab bar width setting and range validation") }
            exit(failures.isEmpty ? 0 : 1)
        }
        if CommandLine.arguments.contains("--spring-load-only") {
            app.finishLaunching()
            let previous = NSWorkspace.shared.frontmostApplication
            let failures = checkSpringLoadedTabs(realDrag: true)
            _ = previous?.activate(options: [])
            for failure in failures { fputs("FAIL: \(failure)\n", stderr) }
            if failures.isEmpty {
                print("PASS: holding a dragged file over a tab switches to it once and does not drop the file")
            }
            exit(failures.isEmpty ? 0 : 1)
        }
        if hoverOnly {
            app.finishLaunching()
            let failures = [false, true].flatMap { detached in
                [true, false].compactMap { checkBackgroundHoverHelp(detached: detached, workspaceName: $0) }
            } + [false, true].compactMap { checkWarningMarkHoverHelp(detached: $0) } + checkNewTabHoverGlow()
            for failure in failures { fputs("FAIL: \(failure)\n", stderr) }
            if failures.isEmpty {
                print(
                    "PASS: visible tab, workspace and warning help, and new tab hover glow, while another app stays active"
                )
            }
            exit(failures.isEmpty ? 0 : 1)
        }
        let host = WorkspaceWindow(
            contentRect: NSRect(x: 100, y: 100, width: 1120, height: 760),
            styleMask: [.borderless, .resizable], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        let chrome = WorkspaceChromeView(frame: .zero)
        host.contentView = chrome
        chrome.workspaceButton.title = "Workspace"
        var failures = checkTabStripFeedback() + checkCommonTabTitlePrefixes()
            + checkCloseSlotsAndWrapping() + checkTabIconStyles() + checkUnderlaidTabIconOpacitySettings()
            + checkTabAppColors() + checkTabPanda()
            + checkIconOnlyTabs()
            + checkCompactTabBar() + checkAutoHiddenTabAppearance()
            + checkTabBarOpacitySettings() + checkTabBarOpacity() + checkSpringLoadedTabs(realDrag: false)

        func settle() {
            for _ in 0 ..< 4 {
                chrome.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
        }
        func checkVisible(_ label: String) {
            settle()
            let visible = chrome.tabs.visibleRect
            print("\(label): strip=\(chrome.tabs.frame), visible=\(visible)")
            if visible.width < 80 || visible.height < 28 {
                failures.append("\(label): tab viewport collapsed")
            }
            for control in [chrome.addButton, chrome.columnSelector, chrome.rowSelector, chrome.permissionButton] {
                let frame = chrome.convert(control.bounds, from: control)
                if frame.isEmpty || !chrome.bounds.contains(frame) {
                    failures.append("\(label): toolbar control is clipped")
                }
            }
            let nameWidth = chrome.workspaceButton.frame.width
            if nameWidth > ceil(chrome.workspaceButton.intrinsicContentSize.width) + 0.5 {
                failures.append("\(label): workspace name is wider than its text (\(nameWidth))")
            }
            for group in chrome.tabs.arrangedSubviews {
                guard let tab = (group as? WorkspaceTabGroup)?.arrangedSubviews.first as? NSButton else {
                    failures.append("\(label): tab button missing")
                    continue
                }
                if group.isHidden || tab.isHidden || tab.bounds.width < 21.5 || tab.bounds.height < 28 {
                    failures.append("\(label): tab has no usable size")
                }
            }
        }
        settle()
        let shortTitle = chrome.appendTab(title: "Tools", selected: false)
        let iconTitle = chrome.appendTab(
            title: "Tools", icon: NSImage(size: NSSize(width: 16, height: 16)), selected: false
        )
        let longTitle = chrome.appendTab(
            title: String(repeating: "Long application window title ", count: 4), selected: true
        )
        checkVisible("mixed title lengths")
        let shortWidth = shortTitle.select.bounds.width
        let longWidth = longTitle.select.bounds.width
        if abs(shortWidth - longWidth) > 1 || abs(iconTitle.select.bounds.width - longWidth) > 1
            || [shortTitle, iconTitle, longTitle].contains(where: { $0.select.alignment != .left }) {
            failures.append("titles with and without icons did not share equal-width, left-aligned slots")
        }
        for _ in 0 ..< 5 {
            chrome.appendTab(title: String(repeating: "Another long window ", count: 4), selected: false)
        }
        checkVisible("mixed title lengths when crowded")
        if longTitle.select.bounds
            .width >= longWidth || abs(shortTitle.select.bounds.width - longTitle.select.bounds.width) > 1 {
            failures.append("crowded tabs did not shrink together")
        }
        chrome.clearTabs()
        settle()
        let single = chrome.appendTab(title: "First application window", selected: true)
        checkVisible("first tab after empty layout")
        let singleWidth = single.select.bounds.width
        for index in 1 ..< 7 {
            chrome.appendTab(title: "Application \(index)", selected: false)
        }
        checkVisible("seven tabs")
        if single.select.bounds.width >= singleWidth {
            failures.append("tabs did not shrink as more were added")
        }
        let wideWidth = single.select.bounds.width
        // Resizing the panes for a warning moves every managed window, which can bring the warning back and forth.
        let normalStage = chrome.stage.frame
        if !chrome.noticeMark.isHidden {
            failures.append("the warning mark showed without a warning")
        }
        _ = chrome.showNotice(.attention("Constraint warning"))
        settle()
        if chrome.stage.frame != normalStage {
            failures.append("a warning resized the panes: \(chrome.stage.frame) from \(normalStage)")
        }
        _ = chrome.showNotice(.information("Normal tab"))
        settle()
        if chrome.stage.frame != normalStage {
            failures.append("clearing a warning resized the panes: \(chrome.stage.frame) from \(normalStage)")
        }
        host.setFrame(NSRect(x: 100, y: 100, width: 720, height: 480), display: false)
        checkVisible("seven tabs in narrow window")
        if single.select.bounds.width > wideWidth + 0.5 {
            failures.append("tabs grew when the window narrowed")
        }
        for index in 7 ..< 20 {
            chrome.appendTab(title: "Application \(index)", selected: false)
        }
        checkVisible("twenty tabs")
        if single.view.frame.width > 56.5 || single.close.frame.width < 18 {
            failures.append("crowded tabs did not compact to 56 points while keeping the close button")
        }
        chrome.workspaceButton.title = String(repeating: "Long workspace name ", count: 6)
        checkVisible("long workspace name with crowded tabs")
        // AppKit's native button title field has a 50-point minimum even though the workspace name constraint is 48.
        if chrome.workspaceButton.frame.width > 50.5 {
            failures.append("crowded tabs did not take space from the workspace name")
        }
        chrome.workspaceButton.title = "Workspace"
        if chrome.tabs.bounds.width <= chrome.tabs.visibleRect.width {
            failures.append("minimum-width tabs did not scroll")
        }
        if let last = chrome.tabs.arrangedSubviews.last {
            chrome.revealTab(last)
            if !chrome.tabs.visibleRect.contains(last.frame) {
                failures.append("last tab could not be revealed")
            }
            let divider = chrome.workspaceButton.superview?.subviews.compactMap { $0 as? NSBox }.first {
                $0.boxType == .separator
            }
            guard let scroll = chrome.tabs.enclosingScrollView else { fatalError("missing tab scroll view") }
            if divider?.isHidden != false || abs((divider?.frame.midX ?? 0) - scroll.frame.minX) > 4 {
                failures.append("scrolling hid the leading tabs without marking the workspace-name boundary")
            }
            chrome.revealTab(single.view)
            if divider?.isHidden != true {
                failures.append("returning to the first tab left a spurious clipping divider")
            }
        }
        chrome.clearTabs()
        settle()
        let releaseIDs = (0 ..< 4).map { _ in UUID() }
        for (id, title) in zip(releaseIDs, ["Release first", "Release target", "Release third", "Release fourth"]) {
            chrome.appendTab(id: id, title: title, selected: false)
        }
        for (tag, group) in chrome.tabs.arrangedSubviews.enumerated() {
            ((group as! WorkspaceTabGroup).arrangedSubviews.first as! NSButton).tag = tag
        }
        var released: [TabReleaseRequest] = []
        chrome.onReleaseTabs = { released.append($0) }
        let rightClick = NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: host.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        )!
        let targetTab = (chrome.tabs.arrangedSubviews[1] as! WorkspaceTabGroup).arrangedSubviews.first as! NSButton
        let releaseMenu = targetTab.menu(for: rightClick)
        chrome.closesWindowsOnRelease = true
        let closeMenu = targetTab.menu(for: rightClick)
        // An open menu still targets the windows and the action it originally offered.
        chrome.clearTabs()
        chrome.appendTab(title: "New tab", selected: true)
        // The × button's setting doesn't change what the menu's release and close commands do.
        for menu in [releaseMenu, closeMenu] {
            let expectations: [(String, [Int], Bool)] = [
                ("タブを解除", [1], false), ("他のタブをすべて解除", [0, 2, 3], false),
                ("右側のタブを解除", [2, 3], false), ("左側のタブを解除", [0], false),
                ("すべてのタブを解除", [0, 1, 2, 3], false),
                ("ウィンドウを閉じる", [1], true), ("他のタブのウィンドウをすべて閉じる", [0, 2, 3], true),
                ("右側のタブのウィンドウを閉じる", [2, 3], true), ("左側のタブのウィンドウを閉じる", [0], true),
                ("すべてのタブのウィンドウを閉じる", [0, 1, 2, 3], true),
            ]
            for (title, indexes, closeWindows) in expectations {
                guard let item = menu?.item(withTitle: L(title)), let action = item.action else {
                    failures.append("tab context menu did not offer \(title)")
                    continue
                }
                released.removeAll()
                _ = NSApp.sendAction(action, to: item.target, from: item)
                if released != [TabReleaseRequest(ids: indexes.map { releaseIDs[$0] }, closeWindows: closeWindows)] {
                    failures
                        .append(
                            "tab context menu performed the wrong action or targeted the wrong windows for \(title)"
                        )
                }
            }
        }
        chrome.closesWindowsOnRelease = false
        chrome.clearTabs()
        settle()
        let pinID = UUID()
        chrome.setTabs([
            WorkspaceTabItem(
                id: pinID, title: "Pin target", toolTip: nil, icon: nil, selected: false,
                hasManagedWindow: true
            ),
        ])
        let pinButton = (chrome.tabs.arrangedSubviews[0] as! WorkspaceTabGroup).arrangedSubviews.first as! NSButton
        pinButton.tag = 0
        var pinRequest: (UUID, Bool)?
        chrome.onSetTabPinned = { pinRequest = ($0, $1) }
        let pinMenu = pinButton.menu(for: rightClick)
        if let pin = pinMenu?.item(withTitle: L("タブを固定")), let action = pin.action {
            NSApp.sendAction(action, to: pin.target, from: pin)
        }
        if pinRequest?.0 != pinID || pinRequest?.1 != true {
            failures.append("tab context menu did not request pinning the selected tab")
        }
        if pinMenu?.items
            .contains(where: { $0.submenu?.item(withTitle: "Control+Shift+Option+Command+3") != nil }) == true {
            failures.append("a pinnable tab still offered per-tab number assignments")
        }
        chrome.setTabs([
            WorkspaceTabItem(
                id: UUID(), title: "Pane pin", toolTip: nil, icon: nil, selected: false, pinned: true
            ),
            WorkspaceTabItem(
                id: UUID(), title: "Tab pin", toolTip: nil, icon: nil, selected: false, tabPinned: true
            ),
        ])
        func pinIndicator(_ index: Int) -> NSImageView? {
            (chrome.tabs.arrangedSubviews[index] as? WorkspaceTabGroup)?.subviews.compactMap { $0 as? NSImageView }
                .first
        }
        let panePinIndicator = pinIndicator(0)
        let tabPinIndicator = pinIndicator(1)
        settle()
        let paneTab = chrome.tabs.arrangedSubviews[0] as? WorkspaceTabGroup
        let pinnedTab = chrome.tabs.arrangedSubviews[1] as? WorkspaceTabGroup
        let pinnedSelect = pinnedTab?.arrangedSubviews.first as? NSButton
        let pinnedClose = pinnedTab?.arrangedSubviews.dropFirst().first
        if panePinIndicator?.isHidden != false
            || panePinIndicator?.accessibilityLabel() != L("固定中")
            || panePinIndicator?.contentTintColor?.isEqual(NSColor.controlAccentColor) != true
            || tabPinIndicator?.isHidden != true
            || pinnedClose?.isHidden != true
            || pinnedSelect?.title != ""
            || pinnedSelect?.image == nil
            || (pinnedTab?.frame.width ?? .greatestFiniteMagnitude) >= (paneTab?.frame.width ?? 0)
            || pinnedTab?.isTabPinned != true
        {
            failures.append("tab pin did not use a compact icon-only style distinct from pane pins")
        }
        chrome.clearTabs()
        settle()
        let regularStageTop = chrome.stage.frame.maxY
        chrome.setAutoHideTabBar(true)
        settle()
        if !chrome.autoHideTabBar || chrome.stage.frame.maxY < regularStageTop + 24 {
            failures.append("auto-hide mode did not expand the managed window area")
        }
        if chrome.autoHiddenToolbarPanel?.isVisible == true {
            failures.append("auto-hidden toolbar panel was visible before hover")
        }
        chrome.setAutoHiddenToolbarVisible(true)
        settle()
        if chrome.autoHiddenToolbarPanel?.isVisible != true
            || chrome.autoHiddenToolbarPanel?.frame.width != host.frame.width
            || chrome.autoHiddenToolbarPanel?.frame.minX != host.frame.minX
            || chrome.autoHiddenToolbarPanel?.frame.maxY != host.frame.maxY
            || chrome.autoHiddenToolbarPanel?.frame.height != 34
        {
            failures.append(
                "auto-hidden toolbar panel did not cover the workspace's top edge: \(String(describing: chrome.autoHiddenToolbarPanel?.frame)) host=\(host.frame)"
            )
        }
        // Like the embedded tab bar, dragging empty space in the auto-hidden bar moves the workspace; the bar now
        // reaches the workspace's left edge, which resizes it instead.
        if let panel = chrome.autoHiddenToolbarPanel, let content = panel.contentView,
           let screen = NSScreen.screens.first
        {
            let emptyPoint = stride(
                from: content.bounds.minX + WorkspaceResize.edgeThickness + 2, to: content.bounds.maxX, by: 4
            )
            .map { NSPoint(x: $0, y: content.bounds.midY) }
            .first { point in
                guard let hit = content.hitTest(point), hit !== content,
                      !String(describing: type(of: hit)).contains("DragSpace")
                else { return false }
                var view: NSView? = hit
                while let current = view, current !== content {
                    if current is NSControl { return false }
                    view = current.superview
                }
                return true
            }
            let hostFrame = host.frame
            if let emptyPoint,
               let down = NSEvent.mouseEvent(
                   with: .leftMouseDown, location: emptyPoint, modifierFlags: [],
                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                   context: nil, eventNumber: 30, clickCount: 1, pressure: 1
               )
            {
                let start = panel.convertPoint(toScreen: emptyPoint)
                let queued = [CGEventType.leftMouseDragged, .leftMouseUp].compactMap { type in
                    CGEvent(
                        mouseEventSource: nil, mouseType: type,
                        mouseCursorPosition: CGPoint(x: start.x + 60, y: screen.frame.maxY - (start.y - 40)),
                        mouseButton: .left
                    )
                    .flatMap { NSEvent(cgEvent: $0) }
                }
                queued.forEach { NSApp.postEvent($0, atStart: false) }
                panel.sendEvent(down)
                while NSApp.nextEvent(
                    matching: [.leftMouseDragged, .leftMouseUp],
                    until: Date(),
                    inMode: .default,
                    dequeue: true
                ) != nil {}
                if host.frame != hostFrame.offsetBy(dx: 60, dy: -40) {
                    failures.append(
                        "dragging empty space in the auto-hidden tab bar did not move the workspace: \(host.frame) from \(hostFrame)"
                    )
                }
                host.setFrame(hostFrame, display: false)
                chrome.updateToolbarPanelFrame()
            } else {
                failures.append("could not find empty space in the auto-hidden tab bar to drag")
            }
        }
        chrome.setAutoHideTabBar(false)
        settle()
        if chrome.autoHideTabBar || chrome.autoHiddenToolbarPanel?.isVisible == true
            || abs(chrome.stage.frame.maxY - regularStageTop) > 0.5
        {
            failures.append("disabling auto-hide did not restore the embedded toolbar layout")
        }
        chrome.clearTabs()
        settle()
        chrome.appendTab(title: "First application window", selected: true)
        checkVisible("first tab after clear")
        if let tab = (chrome.tabs.arrangedSubviews.first as? WorkspaceTabGroup)?.arrangedSubviews.first,
           tab.bounds.width <= wideWidth
        {
            failures.append("tab did not expand again after removing other tabs")
        }
        let target = chrome.appendTab(title: "Drag target", selected: false)
        let board = NSPasteboard(name: NSPasteboard.Name("TabLayoutSmoke-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        chrome.setGrid(WorkspaceGridSize(columns: 2, rows: 1), activeCell: 0)
        for frame in [
            NSRect(x: 0, y: 0, width: 1400, height: 900),
            NSRect(x: 260, y: 190, width: 900, height: 600),
        ] {
            host.setFrame(frame, display: false)
            settle()
            let source = (chrome.tabs.arrangedSubviews.first as! WorkspaceTabGroup).arrangedSubviews.first as! NSButton
            let group = source.superview!
            let anchor = NSPoint(x: 15, y: source.bounds.midY)
            let anchorInGroup = source.convert(anchor, to: group)
            chrome.beginTabDrag(source: source, token: "geometry", anchor: anchor)
            board.setString("geometry", forType: workspaceTabDragType)
            let destination = target.select.convert(
                NSPoint(x: target.select.bounds.midX, y: target.select.bounds.midY), to: nil
            )
            let info = TabLayoutDragInfo(board: board, source: source, window: host, location: destination)
            _ = target.select.draggingUpdated(info)
            let actualAnchor = group.convert(anchorInGroup, to: nil)
            if abs(actualAnchor.x - destination.x) > 1 || chrome.tabDragPreviewPanel?.isVisible == true {
                failures.append("resized window: reordered tab is not under the pointer")
            }
            let panePoint = chrome.gridAreas[0].convert(NSPoint(x: 100, y: 100), to: nil)
            let paneInfo = TabLayoutDragInfo(board: board, source: source, window: host, location: panePoint)
            _ = chrome.draggingUpdated(paneInfo)
            let paneScreenPoint = host.convertPoint(toScreen: panePoint)
            let previewAligned =
                chrome.tabDragPreviewPanel.map {
                    $0.isVisible && abs($0.frame.minX + anchorInGroup.x - paneScreenPoint.x) <= 1
                        && abs($0.frame.minY + anchorInGroup.y - paneScreenPoint.y) <= 1
                } ?? false
            if !previewAligned {
                failures.append("resized window: pane preview is not under the pointer")
            }
            chrome.endTabDrag()
        }
        chrome.setGrid(.single, activeCell: 0)
        settle()
        do {
            let source = (chrome.tabs.arrangedSubviews.first as! WorkspaceTabGroup).arrangedSubviews.first as! NSButton
            chrome.beginTabDrag(source: source, token: "single-pane")
            board.setString("single-pane", forType: workspaceTabDragType)
            let pane = chrome.gridAreas[0]
            let panePoint = host.convertPoint(
                toScreen: pane.convert(NSPoint(x: pane.bounds.midX, y: pane.bounds.midY), to: nil)
            )
            _ = chrome.updateFloatingTab(pasteboard: board, source: source, screenPoint: panePoint)
            if pane.subviews.contains(where: { $0 is WorkspaceTabDropOverlay })
                || chrome.tabDragPreviewPanel?.isVisible != true
            {
                failures.append("a single pane did not show the detached-tab preview without a pane target")
            }
            chrome.endTabDrag()
        }
        settle()
        chrome.showManagedWindows(true)
        let area = chrome.gridAreas[0]
        let areaScreenFrame = host.convertToScreen(area.convert(area.bounds, to: nil))
        let oldRenderedFrame = areaScreenFrame.offsetBy(dx: -80, dy: 0)
        if let coverage = WindowGeometry.confirmedCoverage(for: areaScreenFrame, renderedFrames: [oldRenderedFrame]) {
            chrome.presentFrames([0: coverage])
        } else {
            failures.append("moving pane lost its overlapping coverage")
        }
        if let bitmap = chrome.bitmapImageRepForCachingDisplay(in: chrome.bounds) {
            chrome.cacheDisplay(in: chrome.bounds, to: bitmap)
            for (localPoint, transparent) in [
                (NSPoint(x: area.bounds.midX, y: area.bounds.midY), true),
                (NSPoint(x: area.bounds.maxX - 10, y: area.bounds.midY), false),
            ] {
                let point = chrome.convert(localPoint, from: area)
                let color = bitmap.colorAt(
                    x: Int(point.x * CGFloat(bitmap.pixelsWide) / chrome.bounds.width),
                    y: Int((chrome.bounds.height - point.y) * CGFloat(bitmap.pixelsHigh) / chrome.bounds.height)
                )
                if let alpha = color?.alphaComponent {
                    if transparent ? alpha > 0.01 : alpha < 0.99 {
                        failures.append("moving pane blanked safe overlap or exposed its uncovered edge")
                    }
                } else {
                    failures.append("could not sample moving pane coverage")
                }
            }
        } else {
            failures.append("could not render moving pane coverage")
        }
        let probeHost = WorkspaceWindow(
            contentRect: NSRect(x: 150, y: 150, width: 500, height: 400),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        probeHost.isReleasedWhenClosed = false
        let probe = FrameChangeProbe(frame: .zero)
        probeHost.contentView = probe
        let probeArea = NSView(frame: NSRect(x: 10, y: 10, width: 480, height: 380))
        probe.addSubview(probeArea)
        probe.contentArea = probeArea
        probe.revealsWindow = true
        var preparedChanges = 0
        for iteration in 0 ..< 30 {
            let oldFrame = probeHost.frame
            let nextFrame = oldFrame.offsetBy(dx: iteration.isMultiple(of: 2) ? 100 : -100, dy: 15)
            probe.coveredScreenRect = probeHost.convertToScreen(probeArea.frame)
            probe.onPrepare = { old, proposed in
                preparedChanges += 1
                if old != oldFrame || proposed != nextFrame {
                    failures.append("fast native move prepared coverage after changing the frame")
                }
            }
            probe.onPrepared = {
                guard let bitmap = probe.bitmapImageRepForCachingDisplay(in: probe.bounds) else {
                    failures.append("could not render the pre-move mask")
                    return
                }
                probe.cacheDisplay(in: probe.bounds, to: bitmap)
                let x = iteration.isMultiple(of: 2) ? probeArea.frame.maxX - 5 : probeArea.frame.minX + 5
                let y = probeArea.frame.midY
                let color = bitmap.colorAt(
                    x: Int(x * CGFloat(bitmap.pixelsWide) / probe.bounds.width),
                    y: Int((probe.bounds.height - y) * CGFloat(bitmap.pixelsHigh) / probe.bounds.height)
                )
                if (color?.alphaComponent ?? 0) < 0.99 {
                    failures.append("fast native move left its exposed edge transparent before moving")
                }
            }
            if iteration.isMultiple(of: 2) {
                probeHost.setFrame(nextFrame, display: true)
            } else {
                probeHost.setFrameOrigin(nextFrame.origin)
            }
        }
        if preparedChanges != 30 || probe.finishedChanges != 30 {
            failures.append("native frame changes bypassed the pre-move coverage update")
        }
        probeHost.close()
        if WorkspaceController(name: "Smoke").window.isMovable {
            failures.append(
                "workspace windows use server-side titlebar dragging, which skips the pre-move transparency mask"
            )
        }
        let titleHost = WorkspaceWindow(
            contentRect: NSRect(x: 150, y: 150, width: 500, height: 400),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        titleHost.isReleasedWhenClosed = false
        titleHost.isMovable = false
        titleHost.titlebarAppearsTransparent = true
        titleHost.titleVisibility = .hidden
        let titleProbe = FrameChangeProbe(frame: .zero)
        titleHost.contentView = titleProbe
        titleHost.orderFront(nil)
        let titleFrame = titleHost.frame
        let pressPoint = NSPoint(x: 250, y: titleHost.contentLayoutRect.maxY + 8)
        let pressScreen = titleHost.convertPoint(toScreen: pressPoint)
        if let screen = NSScreen.screens.first,
           let down = NSEvent.mouseEvent(
               with: .leftMouseDown, location: pressPoint, modifierFlags: [],
               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: titleHost.windowNumber,
               context: nil, eventNumber: 1, clickCount: 1, pressure: 1
           )
        {
            var queuedEvents: [NSEvent] = []
            for (offset, type) in [
                (CGFloat(120), CGEventType.leftMouseDragged),
                (CGFloat(-80), CGEventType.leftMouseDragged),
                (CGFloat(180), CGEventType.leftMouseDragged),
                (CGFloat(180), CGEventType.leftMouseUp),
            ] {
                let screenPoint = CGPoint(x: pressScreen.x + offset, y: screen.frame.maxY - pressScreen.y)
                if let cgEvent = CGEvent(
                       mouseEventSource: nil, mouseType: type,
                       mouseCursorPosition: screenPoint, mouseButton: .left
                   ),
                   let event = NSEvent(cgEvent: cgEvent)
                {
                    queuedEvents.append(event)
                }
            }
            if queuedEvents.count == 4 {
                // These events stay in this test application's queue; they do not move the system pointer.
                for event in queuedEvents { NSApp.postEvent(event, atStart: false) }
                titleHost.sendEvent(down)
                if titleProbe.finishedChanges != 3 || titleHost.frame != titleFrame.offsetBy(dx: 180, dy: 0) {
                    failures.append("titlebar mouse tracking bypassed application-controlled frame changes")
                }
            } else {
                failures.append("could not create titlebar tracking events")
            }
        } else {
            failures.append("could not prepare titlebar mouse tracking")
        }
        let control = TitlebarControlProbe(
            frame: NSRect(
                x: 320, y: titleHost.contentLayoutRect.maxY + 1, width: 100, height: 20
            )
        )
        titleProbe.addSubview(control)
        if let event = NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: control.frame.midX, y: control.frame.midY),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: titleHost.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1
        ) {
            titleHost.sendEvent(event)
            if control.mouseDownCount != 1 || titleProbe.finishedChanges != 3 {
                failures.append(
                    "titlebar control clicks=\(control.mouseDownCount), frame changes=\(titleProbe.finishedChanges)"
                )
            }
        } else {
            failures.append("could not create a titlebar control click")
        }
        control.removeFromSuperview()
        let paneCell = PaneCellProbe(frame: titleProbe.bounds.insetBy(dx: 3, dy: 3))
        titleProbe.addSubview(paneCell)
        var resizeEventNumber = 10
        func dragTitleHost(from point: NSPoint, by delta: NSSize) -> NSRect? {
            resizeEventNumber += 1
            guard let screen = NSScreen.screens.first,
                  let down = NSEvent.mouseEvent(
                      with: .leftMouseDown, location: point, modifierFlags: [],
                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: titleHost.windowNumber,
                      context: nil, eventNumber: resizeEventNumber, clickCount: 1, pressure: 1
                  )
            else { return nil }
            let start = titleHost.convertPoint(toScreen: point)
            var queued: [NSEvent] = []
            for type in [CGEventType.leftMouseDragged, .leftMouseUp] {
                let location = CGPoint(x: start.x + delta.width, y: screen.frame.maxY - (start.y + delta.height))
                if let cgEvent = CGEvent(
                       mouseEventSource: nil, mouseType: type,
                       mouseCursorPosition: location, mouseButton: .left
                   ),
                   let event = NSEvent(cgEvent: cgEvent)
                {
                    queued.append(event)
                }
            }
            guard queued.count == 2 else { return nil }
            for event in queued { NSApp.postEvent(event, atStart: false) }
            titleHost.sendEvent(down)
            return titleHost.frame
        }
        let resizeChecks: [(String, (NSRect) -> NSPoint, NSSize, (NSRect) -> NSRect)] = [
            (
                "top edge", { NSPoint(x: $0.midX, y: $0.maxY - 2) }, NSSize(width: 0, height: 30),
                { NSRect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height + 30) }
            ),
            (
                "top-right corner", { NSPoint(x: $0.maxX - 2, y: $0.maxY - 2) }, NSSize(width: 20, height: 20),
                { NSRect(x: $0.minX, y: $0.minY, width: $0.width + 20, height: $0.height + 20) }
            ),
            (
                "right edge over a pane cell", { NSPoint(x: $0.maxX - 6, y: $0.midY) }, NSSize(width: 25, height: 0),
                { NSRect(x: $0.minX, y: $0.minY, width: $0.width + 25, height: $0.height) }
            ),
            (
                "bottom-right grip", { NSPoint(x: $0.maxX - 12, y: 12) }, NSSize(width: 30, height: -20),
                { NSRect(x: $0.minX, y: $0.minY - 20, width: $0.width + 30, height: $0.height + 20) }
            ),
        ]
        for (label, point, delta, expected) in resizeChecks {
            let before = titleHost.frame
            paneCell.frame = titleProbe.bounds.insetBy(dx: 3, dy: 3)
            let after = dragTitleHost(from: point(titleProbe.bounds), by: delta)
            if after != expected(before) || paneCell.mouseDownCount != 0 {
                failures.append(
                    "\(label) moved or was swallowed instead of resizing: \(before) -> \(String(describing: after))"
                )
            }
        }
        let beforeCenterClick = titleHost.frame
        paneCell.frame = titleProbe.bounds.insetBy(dx: 3, dy: 3)
        if let event = NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: titleProbe.bounds.midX, y: titleProbe.bounds.midY),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: titleHost.windowNumber, context: nil, eventNumber: 30, clickCount: 1, pressure: 1
        ) {
            titleHost.sendEvent(event)
            if paneCell.mouseDownCount != 1 || titleHost.frame != beforeCenterClick {
                failures.append(
                    "a click inside a pane was taken by workspace resizing: clicks=\(paneCell.mouseDownCount) \(beforeCenterClick) -> \(titleHost.frame)"
                )
            }
        }
        titleHost.close()
        let otherHost = WorkspaceWindow(
            contentRect: NSRect(x: 1400, y: 120, width: 900, height: 600),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        otherHost.isReleasedWhenClosed = false
        let otherChrome = WorkspaceChromeView(frame: .zero)
        otherHost.contentView = otherChrome
        for index in 0 ..< 3 {
            let tab = otherChrome.appendTab(title: "Destination \(index)", selected: index == 0)
            tab.select.tag = index
        }
        otherChrome.setGrid(WorkspaceGridSize(columns: 2, rows: 1), activeCell: 0)
        otherChrome.layoutSubtreeIfNeeded()
        let source =
            (chrome.tabs.arrangedSubviews.first as! WorkspaceTabGroup).arrangedSubviews.first as! WorkspaceTabButton
        let transferToken = "cross-workspace"
        board.setString(transferToken, forType: workspaceTabDragType)
        chrome.beginTabDrag(source: source, token: transferToken)
        otherChrome.acceptsExternalTab = { token, button in token == transferToken && button === source }
        let destinationGroup = otherChrome.tabs.arrangedSubviews[1] as! WorkspaceTabGroup
        let destinationButton = destinationGroup.arrangedSubviews.first as! WorkspaceTabButton
        var received: (String, Int?, Int?)?
        otherChrome.onExternalTabDrop = { token, button, index, cell in
            guard button === source else { return false }
            received = (token, index, cell)
            return true
        }
        let tabPoint = destinationButton.convert(NSPoint(x: 1, y: destinationButton.bounds.midY), to: nil)
        let tabInfo = TabLayoutDragInfo(board: board, source: source, window: otherHost, location: tabPoint)
        let entered = destinationButton.draggingEntered(tabInfo)
        let tabMarkerFrame = otherChrome.windowDropPanel?.frame
        let previousKey = NSApp.keyWindow
        if let marker = otherChrome.windowDropPanel {
            if marker.frame != tabMarkerFrame || marker.frame.width != 3 || marker.frame.height != 28
                || !marker.isVisible || !marker.ignoresMouseEvents || marker.isKeyWindow
                || NSApp.keyWindow !== previousKey
                || marker.contentView?.subviews.contains(where: { $0 is NSTextField }) == true
            {
                failures.append("tab transfers did not retain their thin, nonactivating insertion line")
            }
            let expectedX = otherHost.convertPoint(toScreen: destinationGroup.convert(.zero, to: nil)).x
            if abs(marker.frame.minX - expectedX) > 1
                || otherChrome.tabInsertionIndex(at: otherHost.convertPoint(toScreen: tabPoint)) != 1
            {
                failures.append("the insertion line did not match its actual tab insertion position")
            }
        } else {
            failures.append("the tab insertion line was not created")
        }
        otherChrome.showWindowDropTarget(
            at: otherHost.convertPoint(toScreen: tabPoint), requiresPermission: false,
            application: .current, title: "Dragged window"
        )
        if let preview = otherChrome.windowDropPreview {
            if otherChrome.tabs.arrangedSubviews.firstIndex(of: preview) != 1
                || preview.alphaValue >= 1 || otherChrome.windowDropPanel?.isVisible != true
                || otherChrome.windowDropPanel?.ignoresMouseEvents != true
                || (otherChrome.windowDropPanel?.frame.width ?? 0) <= preview.frame.width
                || (otherChrome.windowDropPanel?.level ?? .normal) <= .normal
                || (preview as? NSStackView)?.arrangedSubviews.compactMap({ $0 as? NSButton })
                .first?.title != "Dragged window"
                || NSApp.keyWindow !== previousKey
            {
                failures.append("ordinary window addition did not show the tab bar and insertion preview in front")
            }
            otherChrome.layoutSubtreeIfNeeded()
            let previewPoint = otherHost.convertPoint(
                toScreen: preview.convert(NSPoint(x: preview.bounds.midX, y: preview.bounds.midY), to: nil)
            )
            if otherChrome.tabInsertionIndex(at: previewPoint) != 1 {
                failures.append("the preview did not preserve the insertion index under the pointer")
            }
            let last = otherChrome.tabs.arrangedSubviews.last!
            let endPoint = otherHost.convertPoint(
                toScreen: last.convert(NSPoint(x: last.bounds.maxX - 1, y: last.bounds.midY), to: nil)
            )
            otherChrome.showWindowDropTarget(at: endPoint, requiresPermission: false)
            if otherChrome.tabs.arrangedSubviews.last !== preview
                || otherChrome.tabInsertionIndex(at: endPoint) != 3
            {
                failures.append("the translucent preview did not follow the insertion position")
            }
        } else {
            failures.append("the ordinary window-addition preview was not created")
        }
        _ = destinationButton.draggingUpdated(tabInfo)
        if otherChrome.windowDropPanel?.frame != tabMarkerFrame
            || otherChrome.windowDropPanel?.contentView?.subviews.contains(where: { !$0.isHidden && $0 is NSTextField })
            == true || otherChrome.windowDropPreview != nil
        {
            failures.append("switching from window addition to tab transfer retained a wide bar or visible label")
        }
        if entered != .move || chrome.tabDragPreviewPanel?.isVisible != true
            || !destinationButton.performDragOperation(tabInfo) || received?.1 != 1 || received?.2 != nil
        {
            failures.append("another workspace rejected the tab, lost its preview, or chose the wrong insertion index")
        }
        received = nil
        let cell = otherChrome.gridAreas[0]
        let cellPoint = cell.convert(NSPoint(x: 100, y: 100), to: nil)
        let cellInfo = TabLayoutDragInfo(board: board, source: source, window: otherHost, location: cellPoint)
        func highlightedPanes() -> [Int] {
            otherChrome.gridAreas.indices.filter { index in
                otherChrome.gridAreas[index].subviews.contains { $0 is WorkspaceTabDropOverlay && !$0.isHidden }
            }
        }
        _ = otherChrome.draggingUpdated(cellInfo)
        if highlightedPanes() != [0] {
            failures.append("a cross-workspace pane hover did not highlight just the receiving pane")
        }
        _ = destinationButton.draggingUpdated(tabInfo)
        if !highlightedPanes().isEmpty || otherChrome.windowDropPanel?.isVisible != true {
            failures.append(
                "returning to the destination tab strip did not replace the pane highlight with the insertion line"
            )
        }
        if !otherChrome.performDragOperation(cellInfo) || received?.2 != 0 || received?.1 != nil {
            failures.append("cross-workspace pane drop did not select the destination pane")
        }
        otherChrome.hideExternalTabTargets()
        otherChrome.setGrid(.single, activeCell: 0)
        otherChrome.layoutSubtreeIfNeeded()
        received = nil
        let singlePane = otherChrome.gridAreas[0]
        let singlePanePoint = singlePane.convert(NSPoint(x: singlePane.bounds.midX, y: singlePane.bounds.midY), to: nil)
        let singlePaneInfo = TabLayoutDragInfo(
            board: board, source: source, window: otherHost, location: singlePanePoint
        )
        let expectedIndex = otherChrome.tabInsertionIndex(at: otherHost.convertPoint(toScreen: singlePanePoint))
        if singlePane.subviews.contains(where: { $0 is WorkspaceTabDropOverlay })
            || otherChrome.draggingUpdated(singlePaneInfo) != .move || otherChrome.windowDropPanel?.isVisible != true
            || otherChrome.windowDropPanel?.frame.width != 3 || !otherChrome.performDragOperation(singlePaneInfo)
            || received?.1 != expectedIndex || received?.2 != nil
        {
            failures.append("a single-pane workspace did not treat its pane as the tab bar for cross-workspace drops")
        }
        board.setString("stale-token", forType: workspaceTabDragType)
        if destinationButton.draggingEntered(tabInfo) != [] || destinationButton.performDragOperation(tabInfo) {
            failures.append("another workspace accepted a stale tab drag")
        }
        otherChrome.clearTabs()
        otherChrome.layoutSubtreeIfNeeded()
        board.setString(transferToken, forType: workspaceTabDragType)
        received = nil
        let emptyInfo = TabLayoutDragInfo(
            board: board, source: source, window: otherHost,
            location: NSPoint(x: 150, y: otherChrome.bounds.maxY - 16)
        )
        if otherChrome.draggingEntered(emptyInfo) != .move || !otherChrome.performDragOperation(emptyInfo)
            || received?.1 != 0 || received?.2 != nil
        {
            failures.append("an empty workspace could not receive its first tab")
        }
        otherChrome.hideExternalTabTargets()
        if cell.subviews.contains(where: { $0 is WorkspaceTabDropOverlay })
            || otherChrome.windowDropPanel?.isVisible == true
        {
            failures.append("cross-workspace target cleanup left pane overlays behind")
        }
        chrome.endTabDrag()
        var ended: (String, Bool)?
        chrome.onTabDragEnd = { token, _, _, cancelled in ended = (token, cancelled) }
        source.onDragBegin?(source, transferToken, NSPoint(x: 10, y: 10), NSImage(size: NSSize(width: 100, height: 32)))
        chrome.endTabDrag()
        source.onDragEnd?(board, NSPoint(x: 1800, y: 100), true)
        if ended?.0 != transferToken || ended?.1 != true {
            failures.append("ending a cancelled or already-cleaned drag lost its transfer token")
        }
        otherHost.close()
        var mouseCompletions: [(NSPoint, Bool)] = []
        chrome.onTabDragEnd = { token, board, point, cancelled in
            if board.string(forType: workspaceTabDragType) != token {
                failures.append("mouse tracking lost its transfer token before completion")
            }
            mouseCompletions.append((point, cancelled))
            if !cancelled, host.frame.contains(point), chrome.tabRowContains(point) || chrome.gridAreas.count > 1 {
                _ = chrome.completeTabDrop(pasteboard: board, source: source, screenPoint: point)
            }
        }
        func replayTabDrag(to destination: NSPoint, escape: Bool, completes: Bool = true) {
            guard let screen = NSScreen.screens.first else {
                failures.append("could not find a screen for mouse tracking")
                return
            }
            let press = source.convert(NSPoint(x: 15, y: source.bounds.midY), to: nil)
            let start = host.convertPoint(toScreen: press)
            var events: [NSEvent] = []
            for (point, type) in [
                (NSPoint(x: start.x + 6, y: start.y), CGEventType.leftMouseDragged),
                (destination, CGEventType.leftMouseDragged),
            ] {
                if let cg = CGEvent(
                       mouseEventSource: nil, mouseType: type,
                       mouseCursorPosition: CGPoint(x: point.x, y: screen.frame.maxY - point.y), mouseButton: .left
                   ),
                   let event = NSEvent(
                       cgEvent: cg
                   ) {
                    events.append(event)
                }
            }
            let completion: NSEvent?
            if escape {
                completion = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber,
                    context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                    isARepeat: false, keyCode: 53
                )
            } else {
                completion = CGEvent(
                    mouseEventSource: nil, mouseType: .leftMouseUp,
                    mouseCursorPosition: CGPoint(x: destination.x, y: screen.frame.maxY - destination.y),
                    mouseButton: .left
                ).flatMap { NSEvent(cgEvent: $0) }
            }
            guard events.count == 2, let completion,
                  let down = NSEvent.mouseEvent(
                      with: .leftMouseDown, location: press, modifierFlags: [],
                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber,
                      context: nil, eventNumber: 3, clickCount: 1, pressure: 1
                  )
            else {
                failures.append("could not create tab mouse tracking events")
                return
            }
            if completes { events.append(completion) }
            for event in events { NSApp.postEvent(event, atStart: false) }
            source.mouseDown(with: down)
        }
        let outside = NSPoint(x: host.frame.maxX + 300, y: host.frame.midY)
        let originalViews = chrome.tabs.arrangedSubviews.map { ObjectIdentifier($0) }
        replayTabDrag(to: outside, escape: false)
        if mouseCompletions.count != 1 || mouseCompletions.first?.0 != outside || mouseCompletions.first?.1 != false
            || chrome.tabs.arrangedSubviews.map({ ObjectIdentifier($0) }) != originalViews
            || chrome.tabDragPreviewPanel?.isVisible == true
        {
            failures.append("releasing a tab outside was lost or classified as cancellation")
        }
        replayTabDrag(to: outside, escape: true)
        if mouseCompletions.count != 2 || mouseCompletions.last?.1 != true
            || chrome.tabDragPreviewPanel?.isVisible == true
        {
            failures.append("Escape did not cancel tab tracking and remove its preview")
        }
        for (index, group) in chrome.tabs.arrangedSubviews.enumerated() {
            (group as! WorkspaceTabGroup).arrangedSubviews.compactMap { $0 as? WorkspaceTabButton }.first?.tag = index
        }
        var committedOrder: [Int]?
        chrome.onReorderTabs = { committedOrder = $0 }
        let neighbor = chrome.tabs.arrangedSubviews[1]
        let neighborPoint = host.convertPoint(
            toScreen: neighbor.convert(
                NSPoint(x: neighbor.bounds.maxX - 5, y: neighbor.bounds.midY), to: nil
            )
        )
        replayTabDrag(to: neighborPoint, escape: false)
        if committedOrder != [1, 0] {
            failures.append("application-controlled mouse tracking no longer committed local tab reordering")
        }
        var movedCell: Int?
        chrome.onMoveTab = { _, cell in movedCell = cell }
        chrome.setGrid(WorkspaceGridSize(columns: 2, rows: 1), activeCell: 0)
        settle()
        let ownPane = chrome.gridAreas[0]
        replayTabDrag(
            to: host.convertPoint(
                toScreen: ownPane.convert(
                    NSPoint(x: ownPane.bounds.midX, y: ownPane.bounds.midY), to: nil
                )
            ), escape: false
        )
        if movedCell != 0 {
            failures.append("application-controlled mouse tracking no longer committed local pane moves")
        }
        chrome.setGrid(.single, activeCell: 0)
        settle()
        for (index, group) in chrome.tabs.arrangedSubviews.enumerated() {
            (group as! WorkspaceTabGroup).arrangedSubviews.compactMap { $0 as? WorkspaceTabButton }.first?.tag = index
        }
        movedCell = nil
        committedOrder = nil
        let tabViews = chrome.tabs.arrangedSubviews
        let sourceGroup = source.superview!
        let sourceIndex = tabViews.firstIndex(of: sourceGroup)!
        let neighborIndex = sourceIndex + 1 < tabViews.count ? sourceIndex + 1 : sourceIndex - 1
        let neighborFrame = chrome.tabs.convert(tabViews[neighborIndex].frame, to: nil)
        let floatingCenter = neighborIndex > sourceIndex ? neighborFrame.maxX - 2 : neighborFrame.minX + 2
        let pressOffset = source.convert(NSPoint(x: 15, y: 0), to: sourceGroup).x
        let destinationX = floatingCenter - sourceGroup.frame.width / 2 + pressOffset
        let onlyPane = chrome.gridAreas[0]
        let onlyPaneY = onlyPane.convert(NSPoint(x: 0, y: onlyPane.bounds.midY), to: nil).y
        replayTabDrag(to: host.convertPoint(toScreen: NSPoint(x: destinationX, y: onlyPaneY)), escape: false)
        if movedCell != nil || committedOrder != nil {
            failures.append(
                "releasing a tab over the only pane unexpectedly reordered or moved it: moved=\(String(describing: movedCell)) order=\(String(describing: committedOrder))"
            )
        }
        // Another app activated during the drag may receive its mouse-up; tracking must end once the button is up.
        let completionsBeforeLostRelease = mouseCompletions.count
        var trackingHung = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            guard mouseCompletions.count == completionsBeforeLostRelease, let screen = NSScreen.screens.first else {
                return
            }
            trackingHung = true
            let point = CGPoint(x: outside.x, y: screen.frame.maxY - outside.y)
            if let up = CGEvent(
                mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left
            )
            .flatMap({ NSEvent(cgEvent: $0) }) {
                NSApp.postEvent(up, atStart: false)
            }
        }
        replayTabDrag(to: outside, escape: false, completes: false)
        if trackingHung || mouseCompletions.count != completionsBeforeLostRelease + 1
            || mouseCompletions.last?.1 != false || chrome.tabDragPreviewPanel?.isVisible == true
        {
            failures.append("a tab drag whose mouse-up went to another app kept tracking after the button was released")
        }
        host.close()
        let autoHideController = WorkspaceController(name: "Auto-hide smoke")
        autoHideController.window.orderFrontRegardless()
        autoHideController.setAutoHideTabs(true)
        let revealPoint = NSPoint(
            x: autoHideController.autoHideHoverFrame.midX,
            y: autoHideController.autoHideHoverFrame.midY
        )
        let outsidePoint = NSPoint(
            x: autoHideController.window.frame.maxX + 80,
            y: autoHideController.window.frame.maxY - 2
        )
        let hoverStart = ProcessInfo.processInfo.systemUptime
        autoHideController.updateAutoHiddenTabBar(at: revealPoint, now: hoverStart)
        if autoHideController.isAutoHiddenToolbarVisible {
            failures.append("auto-hidden toolbar appeared without the hover delay")
        }
        autoHideController.updateAutoHiddenTabBar(at: revealPoint, now: hoverStart + 0.1)
        if !autoHideController.isAutoHiddenToolbarVisible {
            failures.append("hovering at the top edge did not reveal the auto-hidden toolbar within 0.1 s")
        }
        autoHideController.updateAutoHiddenTabBar(at: outsidePoint, now: hoverStart + 0.4)
        autoHideController.updateAutoHiddenTabBar(at: outsidePoint, now: hoverStart + 1.3)
        if autoHideController.isAutoHiddenToolbarVisible {
            failures.append("auto-hidden toolbar remained visible after leaving it")
        }
        if let autoHideChrome = autoHideController.window.contentView as? WorkspaceChromeView {
            let probe = MenuTrackingProbe()
            func checkMenuKeepsToolbar(_ label: String, fallback: NSMenu?, open: () -> Void) {
                let start = ProcessInfo.processInfo.systemUptime
                autoHideController.updateAutoHiddenTabBar(at: revealPoint, now: start)
                autoHideController.updateAutoHiddenTabBar(at: revealPoint, now: start + 0.1)
                guard autoHideController.isAutoHiddenToolbarVisible else {
                    failures.append("\(label): could not reveal the auto-hidden toolbar")
                    return
                }
                var visibleWhileOpen = false
                // Input from the person at the Mac can close a menu before the check runs; try once more.
                let tracked = (0 ..< 2).contains { _ in
                    probe.run(fallback: fallback, open: open) { menu in
                        // AppKit reports a submenu opening and closing while the pointer passes over its item.
                        for submenu in menu.items.compactMap(\.submenu) {
                            submenu.delegate?.menuWillOpen?(submenu)
                            submenu.delegate?.menuDidClose?(submenu)
                        }
                        let now = ProcessInfo.processInfo.systemUptime
                        autoHideController.updateAutoHiddenTabBar(at: outsidePoint, now: now + 0.4)
                        autoHideController.updateAutoHiddenTabBar(at: outsidePoint, now: now + 1.3)
                        visibleWhileOpen = autoHideController.isAutoHiddenToolbarVisible
                    }
                }
                if !tracked {
                    failures.append("\(label): the menu did not open")
                } else if !visibleWhileOpen {
                    failures.append("\(label): the auto-hidden toolbar hid while its menu was still open")
                }
                let closed = ProcessInfo.processInfo.systemUptime
                autoHideController.updateAutoHiddenTabBar(at: outsidePoint, now: closed + 0.4)
                autoHideController.updateAutoHiddenTabBar(at: outsidePoint, now: closed + 1.3)
                if autoHideController.isAutoHiddenToolbarVisible {
                    failures.append("\(label): the auto-hidden toolbar stayed after its menu closed")
                    autoHideChrome.hideAutoHiddenToolbar()
                }
            }
            let workspaceMenu = autoHideChrome.workspaceMenu?()
            checkMenuKeepsToolbar("workspace menu with a pane submenu", fallback: workspaceMenu) {
                workspaceMenu?.popUp(
                    positioning: nil, at: NSPoint(x: 0, y: autoHideChrome.workspaceButton.bounds.height),
                    in: autoHideChrome.workspaceButton
                )
            }
            checkMenuKeepsToolbar("column selector", fallback: autoHideChrome.columnSelector.menu) {
                autoHideChrome.columnSelector.performClick(nil)
            }
        } else {
            failures.append("auto-hide smoke workspace has no tab bar")
        }
        if let screen = autoHideController.window.screen {
            let frontController = WorkspaceController(name: "Menu bar front smoke")
            defer {
                frontController.quitting = true
                frontController.window.orderOut(nil)
            }
            frontController.window.orderFrontRegardless()
            let activation = WorkspaceActivation(controllers: { [frontController, autoHideController] })
            let menuBarPoint = NSPoint(x: screen.frame.midX, y: screen.frame.maxY - 1)
            activation.orderedWindows = { [frontController.window, autoHideController.window] }
            if activation.menuBarRevealTarget(at: menuBarPoint, screens: [screen]) != nil {
                failures.append("the menu bar revealed a workspace behind the front workspace on its display")
            }
            activation.orderedWindows = { [autoHideController.window, frontController.window] }
            if activation.menuBarRevealTarget(at: menuBarPoint, screens: [screen]) !== autoHideController {
                failures.append("the menu bar did not target the front auto-hidden workspace on its display")
            }
            let belowMenuBar = NSPoint(x: screen.frame.midX, y: screen.visibleFrame.maxY - 20)
            if activation.menuBarRevealTarget(at: belowMenuBar, screens: [screen]) != nil {
                failures.append("a point below the menu bar targeted a workspace")
            }
            let menuStart = ProcessInfo.processInfo.systemUptime
            autoHideController.updateAutoHiddenTabBar(at: menuBarPoint, now: menuStart)
            autoHideController.updateAutoHiddenTabBar(at: menuBarPoint, now: menuStart + 0.1)
            if autoHideController.isAutoHiddenToolbarVisible {
                failures.append("the menu bar revealed the auto-hidden toolbar while the option was off")
            }
            autoHideController.updateAutoHiddenTabBar(at: menuBarPoint, hoveringMenuBar: true, now: menuStart + 0.2)
            autoHideController.updateAutoHiddenTabBar(at: menuBarPoint, hoveringMenuBar: true, now: menuStart + 0.3)
            if !autoHideController.isAutoHiddenToolbarVisible {
                failures.append("hovering the menu bar did not reveal the auto-hidden toolbar")
            }
            autoHideController.updateAutoHiddenTabBar(at: belowMenuBar, now: menuStart + 0.5)
            autoHideController.updateAutoHiddenTabBar(at: belowMenuBar, now: menuStart + 1.4)
            if autoHideController.isAutoHiddenToolbarVisible {
                failures.append("the toolbar revealed from the menu bar stayed visible after the pointer left")
            }
            autoHideController.setAutoHideTabs(false)
            if activation.menuBarRevealTarget(at: menuBarPoint, screens: [screen]) != nil {
                failures.append("the menu bar targeted a workspace whose tab bar is not hidden")
            }
        } else {
            failures.append("auto-hide smoke workspace has no screen")
        }
        failures += checkTabBarHideDelay(autoHideController, edge: revealPoint, outside: outsidePoint)
        autoHideController.window.orderOut(nil)
        failures += positionChecks()
        if failures.isEmpty {
            print(
                "PASS: tab layout, icon-only tabs, cross-workspace drops, actual tab mouse release/Escape, and movement masks"
            )
            exit(0)
        }
        failures.forEach { fputs("FAIL: \($0)\n", stderr) }
        exit(1)
    }

    @MainActor
    private static func positionChecks() -> [String] {
        var failures: [String] = []
        let host = WorkspaceWindow(
            contentRect: NSRect(x: 100, y: 100, width: 720, height: 480),
            styleMask: [.borderless, .resizable], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        let chrome = WorkspaceChromeView(frame: .zero)
        host.contentView = chrome
        chrome.workspaceButton.title = "Workspace"
        for index in 0 ..< 20 {
            let tab = chrome.appendTab(title: "Window \(index)", selected: index == 0)
            tab.select.tag = index
        }
        host.orderFrontRegardless()
        defer { host.close() }
        func settle() {
            for _ in 0 ..< 4 {
                chrome.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
        }
        for position in TabBarPosition.allCases {
            chrome.setTabBarPosition(position)
            settle()
            let stage = chrome.stage.frame
            switch position {
            case .top:
                if stage.maxY > chrome.bounds.maxY - 33 { failures.append("top tab bar did not reserve space") }
            case .bottom:
                if stage.minY < chrome.bounds.minY + 36 { failures.append("bottom tab bar did not reserve space") }
            case .left:
                if stage.minX < chrome.bounds.minX + 190 { failures.append("left tab bar did not reserve space") }
            case .right:
                if stage.maxX > chrome.bounds.maxX - 190 { failures.append("right tab bar did not reserve space") }
            }
            if position.isVertical {
                if chrome.tabs.orientation != .vertical || chrome.tabs.visibleRect.width < 175
                    || chrome.tabs.visibleRect.height < 50 || chrome.tabs.bounds.height <= chrome.tabs.visibleRect
                    .height
                {
                    failures.append("\(position): vertical tabs did not have a scrollable viewport")
                }
            } else if chrome.tabs.orientation != .horizontal || chrome.tabs.visibleRect.height < 28 {
                failures.append("\(position): horizontal tabs did not have a usable viewport")
            }
            for control in [chrome.addButton, chrome.columnSelector, chrome.rowSelector, chrome.permissionButton] {
                let frame = chrome.convert(control.bounds, from: control)
                if frame.isEmpty || !chrome.bounds.contains(frame) {
                    failures.append("\(position): toolbar control was clipped")
                }
            }
            guard let last = chrome.tabs.arrangedSubviews.last else {
                failures.append("\(position): tabs disappeared")
                continue
            }
            chrome.revealTab(last)
            settle()
            if !chrome.tabs.visibleRect.contains(last.frame) {
                failures.append("\(position): last tab could not be revealed")
            }
            let point = position.isVertical
                ? NSPoint(x: last.bounds.midX, y: last.bounds.maxY - 1)
                : NSPoint(x: last.bounds.minX + 1, y: last.bounds.midY)
            let screenPoint = host.convertPoint(toScreen: last.convert(point, to: nil))
            if chrome.tabInsertionIndex(at: screenPoint) != 19 {
                failures.append("\(position): insertion index did not follow tab order")
            }
            chrome.showWindowDropTarget(at: screenPoint, requiresPermission: false)
            if chrome.windowDropPreview == nil || chrome.windowDropPanel?.isVisible != true
                || chrome.tabInsertionIndex(at: screenPoint) != 19
            {
                failures.append("\(position): window drop preview was missing or misplaced")
            }
            chrome.hideWindowDropTarget()
            if position.isVertical {
                let sourceGroup = chrome.tabs.arrangedSubviews[18] as! WorkspaceTabGroup
                let source = sourceGroup.arrangedSubviews.first as! WorkspaceTabButton
                let originalOrder = chrome.tabs.arrangedSubviews.compactMap {
                    ($0 as? WorkspaceTabGroup)?.arrangedSubviews.first as? WorkspaceTabButton
                }.map(\.tag)
                var committed: [Int]?
                chrome.onReorderTabs = { committed = $0 }
                let board = NSPasteboard.withUniqueName()
                board.setString("vertical-reorder", forType: workspaceTabDragType)
                chrome.beginTabDrag(source: source, token: "vertical-reorder")
                let destination = host.convertPoint(
                    toScreen: last.convert(NSPoint(x: last.bounds.midX, y: last.bounds.minY + 1), to: nil)
                )
                _ = chrome.updateFloatingTab(pasteboard: board, source: source, screenPoint: destination)
                let dropped = chrome.performTabReorder(
                    pasteboard: board, source: source, screenPoint: destination
                )
                var expected = originalOrder
                expected.append(expected.remove(at: 18))
                if !dropped || committed != expected {
                    failures.append("\(position): vertical tab reorder did not follow the pointer")
                }
                board.releaseGlobally()

                let incoming = NSButton(title: "Incoming", target: nil, action: nil)
                let incomingBoard = NSPasteboard.withUniqueName()
                incomingBoard.setString("incoming", forType: workspaceTabDragType)
                chrome.acceptsExternalTab = { token, button in token == "incoming" && button === incoming }
                var receivedIndex: Int?
                chrome.onExternalTabDrop = { _, _, index, _ in
                    receivedIndex = index
                    return true
                }
                let target = chrome.tabs.arrangedSubviews[18]
                chrome.revealTab(target)
                settle()
                let incomingPoint = host.convertPoint(
                    toScreen: target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.maxY - 1), to: nil)
                )
                let expectedIndex = chrome.tabInsertionIndex(at: incomingPoint)
                _ = chrome.updateFloatingTab(pasteboard: incomingBoard, source: incoming, screenPoint: incomingPoint)
                if chrome.windowDropPanel?.frame.height != 3 || (chrome.windowDropPanel?.frame.width ?? 0) < 40
                    || !chrome.completeTabDrop(
                        pasteboard: incomingBoard, source: incoming, screenPoint: incomingPoint
                    )
                    || receivedIndex != expectedIndex
                {
                    failures.append("\(position): incoming tab marker or insertion index was incorrect")
                }
                incomingBoard.releaseGlobally()
                chrome.acceptsExternalTab = nil
                chrome.onExternalTabDrop = nil
            }
            chrome.setAutoHideTabBar(true)
            chrome.setAutoHiddenToolbarVisible(true)
            settle()
            let expanded = chrome.stage.frame
            if position.isVertical ? expanded.width < stage.width + 180 : expanded.height < stage.height + 24 {
                failures.append("\(position): auto-hide did not reclaim the tab bar area")
            }
            let handle = chrome.toolbarHoverFrame
            let stageOnScreen = host.convertToScreen(chrome.stage.convert(chrome.stage.bounds, to: nil))
            if !chrome.isAutoHideHandleVisible || min(handle.width, handle.height) < 5
                || stageOnScreen.intersects(handle)
            {
                failures
                    .append("\(position): auto-hidden tab bar left no visible edge handle outside the panes: \(handle)")
            }
            if chrome.autoHiddenToolbarPanel?.isVisible != true
                || !host.frame.contains(chrome.toolbarHoverFrame)
            {
                failures.append("\(position): auto-hidden toolbar or edge hover area was missing")
            }
            if let panel = chrome.autoHiddenToolbarPanel {
                chrome.showWindowDropTarget(
                    at: NSPoint(x: panel.frame.midX, y: panel.frame.midY), requiresPermission: false
                )
                if chrome.windowDropPreview == nil || chrome.windowDropPanel?.frame != panel.frame {
                    failures.append("\(position): auto-hidden window drop preview was not shown on its bar")
                }
                chrome.hideWindowDropTarget()
            }
            chrome.setAutoHideTabBar(false)
            settle()
            if chrome.isAutoHideHandleVisible {
                failures.append("\(position): the auto-hide edge handle stayed after showing the tab bar again")
            }
        }
        do {
            let old = try JSONDecoder().decode(SavedWorkspace.self, from: Data(#"{"name":"old","windows":[]}"#.utf8))
            if old.tabBarPosition != nil { failures.append("old layouts did not preserve the default tab position") }
            let saved = SavedWorkspace(name: "Saved", windows: [], tabBarPosition: .right)
            let restored = try JSONDecoder().decode(SavedWorkspace.self, from: JSONEncoder().encode(saved))
            let controller = WorkspaceController(name: "Position")
            controller.restoreLayout(restored)
            if controller.tabBarPosition != .right {
                failures.append("tab bar position did not survive restoring a saved workspace")
            }
            let menu = controller.tabBarPositionMenu()
            menu.update()
            if menu.items.count != 4 || menu.items[3].state != .on {
                failures.append("tab bar position menu did not reflect the restored position")
            } else if let action = menu.items[1].action {
                _ = NSApp.sendAction(action, to: menu.items[1].target, from: menu.items[1])
                if controller.tabBarPosition != .bottom {
                    failures.append("tab bar position menu did not change the workspace")
                }
            } else {
                failures.append("tab bar position menu did not offer an action")
            }
            controller.quitting = true
            controller.window.orderOut(nil)
        } catch {
            failures.append("tab bar position persistence failed: \(error)")
        }
        chrome.clearTabs()
        let sortableIDs = (0 ..< 3).map { _ in UUID() }
        for id in sortableIDs {
            chrome.appendTab(id: id, title: "Sortable", selected: false)
        }
        var reordered: [Int]?
        chrome.onReorderTabs = { reordered = $0 }
        if !chrome.reorderTab(sortableIDs[0], by: 1) || reordered != [1, 0, 2]
            || chrome.reorderTab(sortableIDs[0], by: -1)
        {
            failures.append("wheel reordering did not request one adjacent tab move or respect an edge")
        }
        return failures
    }
}
