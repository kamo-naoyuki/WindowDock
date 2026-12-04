import AppKit
import WindowDockCore

/// Turns mouse gestures on and picks the gesture of each action, laid out like the keyboard shortcut settings.
@MainActor
final class MouseGestureSettingsWindow: NSObject, NSWindowDelegate {
    static let statusIdentifier = NSUserInterfaceItemIdentifier("mouseGestureStatus")
    static let enableIdentifier = NSUserInterfaceItemIdentifier("mouseGestureEnable")

    private let window: NSWindow
    private let configurationChanged: (MouseGestureConfiguration) -> Void
    private var configuration: MouseGestureConfiguration
    private let rows = NSStackView()
    private let status = NSTextField(labelWithString: "")
    private let scrollView = NSScrollView()
    private var enableToggle: NSButton!
    private var checkboxes: [MouseGestureAction: NSButton] = [:]
    private var popups: [MouseGestureAction: NSPopUpButton] = [:]

    init(configuration: MouseGestureConfiguration, onChange: @escaping (MouseGestureConfiguration) -> Void) {
        self.configuration = configuration
        configurationChanged = onChange
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 620),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.title = L("マウスジェスチャー")
        window.isReleasedWhenClosed = false
        window.delegate = self
        buildContent()
    }

    func show() {
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        updateRowsFrame()
        NSApp.activate(ignoringOtherApps: true)
    }

    func handleStandardClose(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard window.isKeyWindow, event.type == .keyDown, event.keyCode == 13, modifiers == .command else {
            return false
        }
        window.performClose(nil)
        return true
    }

    private func buildContent() {
        guard let content = window.contentView else { return }
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 12
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
        ])

        let description = NSTextField(wrappingLabelWithString: L(
            "ワークスペースの上で右ボタンを押したまま上下左右にドラッグし、ボタンを離すと割り当てた操作を実行します。修飾キーを押しながらの右ドラッグは、そのままアプリに届きます。"
        ))
        description.maximumNumberOfLines = 3
        description.preferredMaxLayoutWidth = 560
        root.addArrangedSubview(description)

        enableToggle = NSButton(
            checkboxWithTitle: L("マウスジェスチャーを使う"), target: self, action: #selector(toggleGestures(_:))
        )
        enableToggle.identifier = Self.enableIdentifier
        enableToggle.state = configuration.isEnabled ? .on : .off
        root.addArrangedSubview(enableToggle)

        status.identifier = Self.statusIdentifier
        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 2
        root.addArrangedSubview(status)

        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 6
        rows.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        rows.translatesAutoresizingMaskIntoConstraints = true
        scrollView.documentView = rows
        root.addArrangedSubview(scrollView)
        scrollView.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 420).isActive = true
        scrollView.setContentHuggingPriority(.defaultLow, for: .vertical)

        let reset = NSButton(title: L("デフォルトに戻す"), target: self, action: #selector(resetDefaults))
        reset.bezelStyle = .rounded
        let resetRow = NSStackView(views: [NSView(), reset])
        resetRow.orientation = .horizontal
        resetRow.distribution = .fill
        resetRow.translatesAutoresizingMaskIntoConstraints = false
        root.addArrangedSubview(resetRow)
        resetRow.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        buildRows()
        updateRows()
    }

    private func buildRows() {
        for action in MouseGestureAction.allCases {
            let title = MouseGestureMonitor.title(of: action)
            let checkbox = NSButton(checkboxWithTitle: title, target: self, action: #selector(toggleAction(_:)))
            checkbox.identifier = NSUserInterfaceItemIdentifier(action.rawValue)
            checkbox.setContentHuggingPriority(.defaultLow, for: .horizontal)
            checkboxes[action] = checkbox

            let popup = NSPopUpButton(frame: .zero, pullsDown: false)
            popup.identifier = NSUserInterfaceItemIdentifier(action.rawValue)
            popup.autoenablesItems = false
            popup.target = self
            popup.action = #selector(chooseGesture(_:))
            popup.setAccessibilityLabel(title)
            for (index, gesture) in MouseGesture.all.enumerated() {
                let item = NSMenuItem(title: gesture.symbol, action: nil, keyEquivalent: "")
                item.tag = index
                popup.menu?.addItem(item)
            }
            popup.widthAnchor.constraint(equalToConstant: 240).isActive = true
            popups[action] = popup

            let row = NSStackView(views: [checkbox, popup])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 12
            row.translatesAutoresizingMaskIntoConstraints = false
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor, constant: -20).isActive = true
        }
        updateRowsFrame()
    }

    /// Shows each action's gesture; a gesture that another action uses names it and can't be chosen.
    private func updateRows() {
        for action in MouseGestureAction.allCases {
            let enabled = configuration.gesture(for: action) != nil
            checkboxes[action]?.state = enabled ? .on : .off
            guard let popup = popups[action] else { continue }
            for item in popup.itemArray {
                let gesture = MouseGesture.all[item.tag]
                let owner = configuration.conflictingAction(for: gesture, excluding: action)
                item.title = owner.map { "\(gesture.symbol)  — \(MouseGestureMonitor.title(of: $0))" } ?? gesture.symbol
                item.isEnabled = owner == nil
            }
            if let gesture = configuration.storedGesture(for: action),
               let index = MouseGesture.all.firstIndex(of: gesture)
            {
                popup.selectItem(withTag: index)
            } else {
                popup.select(nil)
            }
            popup.isEnabled = enabled
        }
    }

    private func updateRowsFrame() {
        let fittingHeight = rows.fittingSize.height
        let availableWidth = (window.contentView?.bounds.width ?? 600) - 40
        rows.setFrameSize(NSSize(width: max(scrollView.contentSize.width, availableWidth), height: fittingHeight))
    }

    private func save(_ updated: MouseGestureConfiguration) {
        configuration = updated
        status.stringValue = ""
        configurationChanged(configuration)
        updateRows()
    }

    @objc private func toggleGestures(_ sender: NSButton) {
        var updated = configuration
        updated.isEnabled = sender.state == .on
        save(updated)
    }

    @objc private func toggleAction(_ sender: NSButton) {
        guard let action = sender.identifier.flatMap({ MouseGestureAction(rawValue: $0.rawValue) }) else { return }
        var updated = configuration
        // An action whose gesture another action took meanwhile gets a free one.
        updated.setEnabled(sender.state == .on, for: action)
        save(updated)
    }

    @objc private func chooseGesture(_ sender: NSPopUpButton) {
        guard let action = sender.identifier.flatMap({ MouseGestureAction(rawValue: $0.rawValue) }),
              MouseGesture.all.indices.contains(sender.selectedTag())
        else { return }
        let gesture = MouseGesture.all[sender.selectedTag()]
        if let conflict = configuration.conflictingAction(for: gesture, excluding: action) {
            updateRows()
            status.stringValue = L("このジェスチャーは「%@」に割り当て済みです。", MouseGestureMonitor.title(of: conflict))
            return
        }
        var updated = configuration
        updated.set(gesture, for: action)
        save(updated)
    }

    @objc private func resetDefaults() {
        var updated = MouseGestureConfiguration.defaults
        updated.isEnabled = configuration.isEnabled
        save(updated)
    }
}
