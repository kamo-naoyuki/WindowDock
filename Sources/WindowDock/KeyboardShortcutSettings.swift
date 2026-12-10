import AppKit
import WindowDockCore

@MainActor
final class KeyboardShortcutSettingsWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let configurationChanged: (KeyboardShortcutConfiguration) -> Void
    private var configuration: KeyboardShortcutConfiguration
    private let rows = NSStackView()
    private let status = NSTextField(labelWithString: "")
    private let scrollView = NSScrollView()
    private var revealToggle: NSButton!
    private var overviewToggle: NSButton!
    private let overviewDelayField = NSTextField()
    private let overviewDelayStepper = NSStepper()
    private let overviewDelayLabel = NSTextField(labelWithString: L("表示までの秒数"))
    private var checkboxes: [KeyboardShortcutAction: NSButton] = [:]
    private var recorders: [KeyboardShortcutAction: ShortcutRecorderField] = [:]

    init(configuration: KeyboardShortcutConfiguration, onChange: @escaping (KeyboardShortcutConfiguration) -> Void) {
        self.configuration = configuration
        configurationChanged = onChange
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 700),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.title = L("キーボードショートカット")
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

    func windowWillClose(_ notification: Notification) {
        recorders.values.forEach { $0.cancelRecording() }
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

        let description = NSTextField(wrappingLabelWithString: L("各操作のショートカットをオン／オフし、入力欄をクリックしてキーを変更できます。"))
        description.maximumNumberOfLines = 2
        root.addArrangedSubview(description)

        revealToggle = NSButton(
            checkboxWithTitle: L("Control+Shiftを押して隠れたタブバーを表示"),
            target: self,
            action: #selector(toggleTabBarReveal(_:))
        )
        revealToggle.state = configuration.revealTabBarWithControlShift ? .on : .off
        root.addArrangedSubview(revealToggle)

        overviewToggle = NSButton(
            checkboxWithTitle: L("押し続けると他のタブのサムネイルを表示"),
            target: self,
            action: #selector(toggleTabOverview(_:))
        )
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 1
        formatter.maximumFractionDigits = 2
        formatter.minimum = NSNumber(value: KeyboardShortcutConfiguration.tabOverviewDelayRange.lowerBound)
        formatter.maximum = NSNumber(value: KeyboardShortcutConfiguration.tabOverviewDelayRange.upperBound)
        overviewDelayField.formatter = formatter
        overviewDelayField.alignment = .right
        overviewDelayField.target = self
        overviewDelayField.action = #selector(overviewDelayEdited(_:))
        overviewDelayField.setAccessibilityLabel(L("表示までの秒数"))
        overviewDelayField.widthAnchor.constraint(equalToConstant: 56).isActive = true
        overviewDelayStepper.minValue = KeyboardShortcutConfiguration.tabOverviewDelayRange.lowerBound
        overviewDelayStepper.maxValue = KeyboardShortcutConfiguration.tabOverviewDelayRange.upperBound
        overviewDelayStepper.increment = 0.1
        overviewDelayStepper.valueWraps = false
        overviewDelayStepper.target = self
        overviewDelayStepper.action = #selector(overviewDelayStepped(_:))
        overviewDelayStepper.setAccessibilityLabel(L("表示までの秒数"))
        let overviewRow = NSStackView(
            views: [overviewToggle, overviewDelayLabel, overviewDelayField, overviewDelayStepper]
        )
        overviewRow.orientation = .horizontal
        overviewRow.alignment = .centerY
        overviewRow.spacing = 8
        overviewRow.setCustomSpacing(20, after: overviewToggle)
        let overviewIndent = NSStackView(views: [overviewRow])
        overviewIndent.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)
        root.addArrangedSubview(overviewIndent)
        updateOverviewControls()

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
        scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 480).isActive = true
        scrollView.setContentHuggingPriority(.defaultLow, for: .vertical)

        let reset = NSButton(
            title: L("デフォルトに戻す"),
            target: self,
            action: #selector(resetDefaults)
        )
        reset.bezelStyle = .rounded
        let resetRow = NSStackView(views: [NSView(), reset])
        resetRow.orientation = .horizontal
        resetRow.distribution = .fill
        resetRow.translatesAutoresizingMaskIntoConstraints = false
        root.addArrangedSubview(resetRow)
        resetRow.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        rebuildRows()
        updateRowsFrame()
    }

    private func rebuildRows() {
        checkboxes.removeAll()
        recorders.removeAll()
        rows.arrangedSubviews.forEach {
            rows.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        for action in KeyboardShortcutAction.allCases {
            let checkbox = NSButton(
                checkboxWithTitle: L(title(for: action)),
                target: self,
                action: #selector(toggleAction(_:))
            )
            checkbox.identifier = NSUserInterfaceItemIdentifier(action.rawValue)
            checkbox.state = configuration.binding(for: action) == nil ? .off : .on
            checkbox.setContentHuggingPriority(.defaultLow, for: .horizontal)
            checkboxes[action] = checkbox

            let recorder = ShortcutRecorderField()
            recorder.identifier = NSUserInterfaceItemIdentifier(action.rawValue)
            recorder.isEditable = false
            recorder.isSelectable = false
            recorder.isBezeled = true
            recorder.alignment = .center
            recorder.setAccessibilityLabel(L(title(for: action)))
            recorder.stringValue = configuration.storedBinding(for: action).map(Self.display) ?? ""
            recorder.isEnabled = configuration.binding(for: action) != nil
            recorder.onRecord = { [weak self] shortcut in
                self?.assign(shortcut, to: action) ?? false
            }
            recorders[action] = recorder
            recorder.widthAnchor.constraint(equalToConstant: 190).isActive = true
            recorder.heightAnchor.constraint(equalToConstant: 28).isActive = true
            let row = NSStackView(views: [checkbox, recorder])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 12
            row.translatesAutoresizingMaskIntoConstraints = false
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
        updateRowsFrame()
    }

    private func updateRowsFrame() {
        let contentSize = scrollView.contentSize
        let fittingHeight = rows.fittingSize.height
        let availableWidth = (window.contentView?.bounds.width ?? 720) - 40
        rows.setFrameSize(NSSize(width: max(contentSize.width, availableWidth), height: fittingHeight))
    }

    @objc private func toggleAction(_ sender: NSButton) {
        guard let rawValue = sender.identifier?.rawValue,
              let action = KeyboardShortcutAction(rawValue: rawValue)
        else { return }
        let enabled = sender.state == .on
        var updated = configuration
        updated.setEnabled(enabled, for: action)
        if enabled, let binding = updated.binding(for: action),
           let conflict = updated.conflictingAction(for: binding, excluding: action) {
            sender.state = .off
            status.stringValue = L("このキーは「%@」に割り当て済みです。", L(title(for: conflict)))
            return
        }
        configuration = updated
        status.stringValue = ""
        configurationChanged(configuration)
        recorders[action]?.isEnabled = enabled
    }

    private func assign(_ shortcut: KeyboardShortcut, to action: KeyboardShortcutAction) -> Bool {
        guard shortcut.isValid else {
            status.stringValue = L("このキーの組み合わせは使用できません。修飾キーを含む別のキーを選んでください。")
            return false
        }
        if let conflict = configuration.conflictingAction(for: shortcut, excluding: action) {
            status.stringValue = L("このキーは「%@」に割り当て済みです。", L(title(for: conflict)))
            return false
        }
        configuration.set(shortcut, for: action)
        status.stringValue = ""
        configurationChanged(configuration)
        return true
    }

    @objc private func toggleTabBarReveal(_ sender: NSButton) {
        configuration.revealTabBarWithControlShift = sender.state == .on
        configurationChanged(configuration)
        updateOverviewControls()
    }

    @objc private func toggleTabOverview(_ sender: NSButton) {
        configuration.showTabOverview = sender.state == .on
        configurationChanged(configuration)
        updateOverviewControls()
    }

    @objc private func overviewDelayEdited(_ sender: NSTextField) {
        setOverviewDelay(sender.doubleValue)
    }

    @objc private func overviewDelayStepped(_ sender: NSStepper) {
        setOverviewDelay((sender.doubleValue * 10).rounded() / 10)
    }

    private func setOverviewDelay(_ delay: Double) {
        configuration.tabOverviewDelay = delay
        configurationChanged(configuration)
        updateOverviewControls()
    }

    /// The thumbnails open from the Control+Shift reveal, so they follow its checkbox.
    private func updateOverviewControls() {
        let reveal = configuration.revealTabBarWithControlShift
        overviewToggle.state = configuration.showTabOverview ? .on : .off
        overviewToggle.isEnabled = reveal
        let delayEnabled = reveal && configuration.showTabOverview
        overviewDelayField.doubleValue = configuration.tabOverviewDelay
        overviewDelayStepper.doubleValue = configuration.tabOverviewDelay
        overviewDelayField.isEnabled = delayEnabled
        overviewDelayStepper.isEnabled = delayEnabled
        overviewDelayLabel.textColor = delayEnabled ? .labelColor : .disabledControlTextColor
    }

    @objc private func resetDefaults() {
        configuration = .defaults
        status.stringValue = ""
        configurationChanged(configuration)
        rebuildRows()
        revealToggle.state = .on
        updateOverviewControls()
        for action in KeyboardShortcutAction.allCases {
            checkboxes[action]?.state = .on
            if let binding = configuration.storedBinding(for: action) {
                recorders[action]?.stringValue = Self.display(binding)
            }
        }
    }

    private func title(for action: KeyboardShortcutAction) -> String {
        switch action {
        case .nextTab: "次のタブ"
        case .previousTab: "前のタブ"
        case .previousUsedTab: "直前に使ったタブ"
        case .selectTab1, .selectTab2, .selectTab3, .selectTab4, .selectTab5,
             .selectTab6, .selectTab7, .selectTab8, .selectTab9, .selectTab10:
            L("タブ%dを選択", action.tabNumber ?? 0)
        case .nextWorkspace: "次のワークスペース"
        case .previousWorkspace: "前のワークスペース"
        case .previousPane: "前のペイン"
        case .nextPane: "次のペイン"
        case .findWindow: "ウィンドウを検索…"
        case .newTab: "新しいタブ"
        case .addWindows: "ウィンドウを追加…"
        case .releaseTab: "選択中のタブを解除"
        case .newWorkspace: "新規ワークスペース"
        case .closeWorkspace: "ワークスペースを閉じる"
        case .minimizeWorkspace: "最小化"
        }
    }

    static func display(_ shortcut: KeyboardShortcut) -> String {
        var result = ""
        if shortcut.modifiers.contains(.control) { result += "⌃" }
        if shortcut.modifiers.contains(.option) { result += "⌥" }
        if shortcut.modifiers.contains(.shift) { result += "⇧" }
        if shortcut.modifiers.contains(.command) { result += "⌘" }
        switch shortcut.keyCode {
        case 36: result += "Return"
        case 48: result += "Tab"
        case 49: result += "Space"
        case 51: result += "Delete"
        case 53: result += "Esc"
        case 123: result += "←"
        case 124: result += "→"
        case 125: result += "↓"
        case 126: result += "↑"
        default: result += shortcut.characters.uppercased()
        }
        return result
    }
}

@MainActor
final class ShortcutRecorderField: NSTextField {
    static var isCapturing = false

    var onRecord: ((KeyboardShortcut) -> Bool)?
    private var isRecording = false
    private var previousValue = ""

    override var acceptsFirstResponder: Bool { true }

    static func capture(_ event: NSEvent, firstResponder: NSResponder?) -> Bool {
        guard isCapturing, event.type == .keyDown,
              let recorder = firstResponder as? ShortcutRecorderField, recorder.isRecording
        else { return false }
        recorder.keyDown(with: event)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        previousValue = stringValue
        isRecording = true
        Self.isCapturing = true
        stringValue = L("キーを押してください…")
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else { return }
        if event.keyCode == 53 {
            cancelRecording()
            return
        }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        var modifiers: KeyboardShortcut.Modifiers = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        let characters = event.charactersIgnoringModifiers ?? ""
        let shortcut = KeyboardShortcut(
            keyCode: event.keyCode, modifiers: modifiers,
            characters: Self.characters(
                for: event.keyCode, fallback: characters.isEmpty ? "Key \(event.keyCode)" : characters
            )
        )
        if onRecord?(shortcut) == true {
            stringValue = KeyboardShortcutSettingsWindow.display(shortcut)
            stopRecording()
        }
    }

    override func resignFirstResponder() -> Bool {
        cancelRecording()
        return super.resignFirstResponder()
    }

    func cancelRecording() {
        if isRecording { stringValue = previousValue }
        stopRecording()
    }

    private func stopRecording() {
        isRecording = false
        Self.isCapturing = false
    }

    private static func characters(for keyCode: UInt16, fallback: String) -> String {
        switch keyCode {
        case 36: "\r"
        case 48: "\t"
        case 49: " "
        case 51: "\u{8}"
        case 123: "\u{F702}"
        case 124: "\u{F703}"
        case 125: "\u{F701}"
        case 126: "\u{F700}"
        default: fallback
        }
    }
}
