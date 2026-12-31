import AppKit
import WindowDockCore

/// Decides whether an update's notes open at launch, and shows them there or from the menu.
@MainActor
final class ReleaseNotesPresenter {
    static let lastSeenKey = "lastSeenReleaseNotesVersion"

    private let notes: [ReleaseNotes]
    private let window: ReleaseNotesWindow
    /// Notes waiting until nothing else asks the user something.
    private(set) var pending: [ReleaseNotes] = []

    init(folder: URL? = Bundle.main.resourceURL?.appendingPathComponent("ReleaseNotes")) {
        notes = Self.load(from: folder)
        window = ReleaseNotesWindow()
    }

    var hasNotes: Bool { !notes.isEmpty }
    var isShown: Bool { window.isVisible }
    var shownText: String { window.text }

    /// Records this version as seen, whether or not its notes open, so turning them on later shows nothing old.
    func applicationLaunched(
        version: String?,
        isLocalBuild: Bool,
        isEnabled: Bool,
        defaults: UserDefaults = .standard
    ) {
        // Local builds have a placeholder version and share the release's preferences.
        guard !isLocalBuild, let version else { return }
        let unseen = ReleaseNotes.unseen(
            in: notes, current: version, lastSeen: defaults.string(forKey: Self.lastSeenKey),
            isNewUser: defaults.data(forKey: "lastWindows") == nil
        )
        defaults.set(version, forKey: Self.lastSeenKey)
        pending = isEnabled ? unseen : []
    }

    func showPending() {
        guard !pending.isEmpty else { return }
        window.show(pending, afterUpdate: true)
        pending = []
    }

    func showAll() {
        pending = []
        window.show(notes, afterUpdate: false)
    }

    func handleStandardClose(_ event: NSEvent) -> Bool { window.handleStandardClose(event) }
    func close() { window.close() }

    private static func load(from folder: URL?) -> [ReleaseNotes] {
        guard let folder,
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else { return [] }
        return ReleaseNotes.sorted(files.filter { $0.pathExtension == "md" }.compactMap { file in
            let name = file.deletingPathExtension().lastPathComponent
            guard let text = try? String(contentsOf: file, encoding: .utf8),
                  let notes = ReleaseNotes(version: name == "next" ? nil : name, text: text)
            else {
                WindowAccess.logger.error("Could not read release notes: \(name, privacy: .public)")
                return nil
            }
            return notes
        })
    }
}

/// A panel, so that reading and closing it after an update doesn't take focus from the application in use.
@MainActor
private final class ReleaseNotesWindow {
    private static let size = NSSize(width: 460, height: 380)
    private let panel: NSPanel
    private let textView: NSTextView

    init() {
        panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel], backing: .buffered, defer: true
        )
        panel.title = L("新機能")
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.contentMinSize = NSSize(width: 320, height: 200)

        let scroll = NSTextView.scrollableTextView()
        textView = scroll.documentView as! NSTextView
        textView.isEditable = false
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 14, height: 14)
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let close = NSButton(title: L("閉じる"), target: panel, action: #selector(NSWindow.performClose(_:)))
        close.keyEquivalent = "\r"
        close.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(scroll)
        content.addSubview(close)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: close.topAnchor, constant: -12),
            close.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            close.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
        ])
        panel.contentView = content
        panel.setContentSize(Self.size)
    }

    var isVisible: Bool { panel.isVisible }
    var text: String { textView.string }

    func close() { panel.close() }

    func show(_ notes: [ReleaseNotes], afterUpdate: Bool) {
        textView.textStorage?.setAttributedString(Self.text(notes))
        textView.scroll(.zero)
        // Workspaces keep raising their windows, so notes that open by themselves float at a corner until closed.
        panel.level = afterUpdate ? .floating : .normal
        if afterUpdate, let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            panel.setFrameOrigin(NSPoint(
                x: visible.maxX - panel.frame.width - 16, y: visible.maxY - panel.frame.height - 16
            ))
            panel.orderFrontRegardless()
        } else {
            panel.center()
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func handleStandardClose(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard panel.isKeyWindow, event.type == .keyDown, event.keyCode == 13,
              modifiers == .command else { return false }
        panel.performClose(nil)
        return true
    }

    private static func text(_ notes: [ReleaseNotes]) -> NSAttributedString {
        let language = Localization.current?.uiLanguage ?? .ja
        let result = NSMutableAttributedString()
        let heading = NSMutableParagraphStyle()
        heading.paragraphSpacing = 6
        let item = NSMutableParagraphStyle()
        item.headIndent = 14
        item.tabStops = [NSTextTab(textAlignment: .left, location: 14)]
        item.paragraphSpacing = 6
        for (index, note) in notes.enumerated() {
            heading.paragraphSpacingBefore = index == 0 ? 0 : 12
            result.append(NSAttributedString(
                string: (note.version.map { "WindowDock \($0)" } ?? L("次のバージョン")) + "\n",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.labelColor,
                    .paragraphStyle: heading.copy(),
                ]
            ))
            for line in note.items(for: language) {
                let text = NSMutableAttributedString(string: "•\t")
                // Only bold is used, and its markers next to Japanese punctuation are not valid Markdown.
                for (position, part) in line.components(separatedBy: "**").enumerated() {
                    text.append(NSAttributedString(string: part, attributes: [
                        .font: NSFont.systemFont(ofSize: 13, weight: position % 2 == 1 ? .semibold : .regular),
                    ]))
                }
                text.append(NSAttributedString(string: "\n"))
                text.addAttributes(
                    [.foregroundColor: NSColor.labelColor, .paragraphStyle: item],
                    range: NSRange(location: 0, length: text.length)
                )
                result.append(text)
            }
        }
        return result
    }
}
