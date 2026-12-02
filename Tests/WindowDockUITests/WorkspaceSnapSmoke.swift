import AppKit
import WindowDockCore

@main
enum WorkspaceSnapSmoke {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let previous = NSWorkspace.shared.frontmostApplication
        application.setActivationPolicy(.accessory)
        DispatchQueue.main.async {
            let failures = checkWorkspaceSnap()
            if let previous { _ = previous.activate(options: []) }
            for failure in failures { fputs("FAIL: \(failure)\n", stderr) }
            if failures.isEmpty { print("PASS: workspace titlebar drag snaps to screen edges") }
            exit(failures.isEmpty ? 0 : 1)
        }
        application.run()
    }

    @MainActor
    private static func checkWorkspaceSnap() -> [String] {
        guard let screen = NSScreen.screens.first else { return ["no screen available for workspace snap check"] }
        let visible = screen.visibleFrame
        let minimum = NSSize(width: 720, height: 480)
        guard visible.width >= minimum.width, visible.height >= minimum.height else {
            return ["screen is too small for the workspace minimum size"]
        }

        func drag(to point: NSPoint, expected: NSRect, label: String) -> String? {
            let host = WorkspaceWindow(
                contentRect: NSRect(x: visible.midX - 420, y: visible.midY - 280, width: 840, height: 560),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            host.isReleasedWhenClosed = false
            host.isMovable = false
            host.minSize = minimum
            let workspace = WorkspaceBackgroundView(frame: NSRect(origin: .zero, size: host.contentLayoutRect.size))
            host.contentView = workspace
            host.orderFrontRegardless()
            defer { host.close() }

            let start = NSPoint(x: host.frame.midX, y: host.frame.midY)
            let local = host.convertPoint(fromScreen: start)
            guard
                let down = NSEvent.mouseEvent(
                    with: .leftMouseDown, location: local, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1
                ),
                let dragged = CGEvent(
                    mouseEventSource: nil, mouseType: .leftMouseDragged,
                    mouseCursorPosition: CGPoint(x: point.x, y: screen.frame.maxY - point.y), mouseButton: .left
                ).flatMap(NSEvent.init(cgEvent:)),
                let up = CGEvent(
                    mouseEventSource: nil, mouseType: .leftMouseUp,
                    mouseCursorPosition: CGPoint(x: point.x, y: screen.frame.maxY - point.y), mouseButton: .left
                ).flatMap(NSEvent.init(cgEvent:))
            else { return "\(label): could not create mouse events" }

            NSApp.postEvent(dragged, atStart: false)
            NSApp.postEvent(up, atStart: false)
            workspace.trackFrameChange(with: down)
            guard host.frame == expected else {
                return "\(label): workspace ended at \(NSStringFromRect(host.frame)), expected \(NSStringFromRect(expected))"
            }
            return nil
        }

        var failures: [String] = []
        if visible.width / 2 >= minimum.width {
            let halfWidth = visible.width / 2
            let left = NSRect(x: visible.minX, y: visible.minY, width: halfWidth, height: visible.height)
            let right = NSRect(
                x: visible.minX + halfWidth, y: visible.minY, width: visible.width - halfWidth, height: visible.height
            )
            if let failure = drag(to: NSPoint(x: visible.minX, y: visible.midY), expected: left, label: "left edge") {
                failures.append(failure)
            }
            if let failure = drag(to: NSPoint(x: visible.maxX, y: visible.midY), expected: right, label: "right edge") {
                failures.append(failure)
            }
        }
        if let failure = drag(to: NSPoint(x: visible.midX, y: visible.maxY), expected: visible, label: "top edge") {
            failures.append(failure)
        }
        return failures
    }
}
