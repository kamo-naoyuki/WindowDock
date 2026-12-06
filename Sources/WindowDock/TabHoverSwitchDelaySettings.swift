import AppKit

@MainActor
struct TabHoverSwitchDelaySettings {
    static let defaultDelay: TimeInterval = 0.6
    static let delayRange = 0.0 ... 3.0
    private static let key = "tabHoverSwitchDelay"
    private static let format = FloatingPointFormatStyle<Double>.number.grouping(.never)
        .precision(.significantDigits(1 ... 17))
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var seconds: TimeInterval {
        guard let value = defaults.object(forKey: Self.key) else { return Self.defaultDelay }
        guard let delay = value as? Double, delay.isFinite, Self.delayRange.contains(delay) else {
            WindowAccess.logger
                .error("Invalid tab hover switch delay: \(String(describing: value), privacy: .public)")
            return Self.defaultDelay
        }
        return delay
    }

    private func save(secondsText: String) -> Bool {
        let text = secondsText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            defaults.removeObject(forKey: Self.key)
        } else {
            guard let delay = text.wholeMatch(of: Self.format)?.output,
                  delay.isFinite,
                  Self.delayRange.contains(delay)
            else { return false }
            defaults.set(delay, forKey: Self.key)
        }
        return true
    }

    func edit() -> Bool {
        let alert = NSAlert()
        alert.messageText = L("ホバー時にタブが切り替わるまでの秒数")
        let help = L(
            "0〜3秒で設定できます。空欄で保存すると既定値 %@ 秒に戻ります。",
            Self.defaultDelay.formatted(Self.format)
        )
        alert.informativeText = help
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = defaults.object(forKey: Self.key) == nil ? "" : seconds.formatted(Self.format)
        field.setAccessibilityLabel(alert.messageText)
        alert.accessoryView = field
        alert.addButton(withTitle: L("保存"))
        alert.addButton(withTitle: L("キャンセル"))
        alert.window.initialFirstResponder = field
        while alert.runModal() == .alertFirstButtonReturn {
            if save(secondsText: field.stringValue) { return true }
            alert.informativeText = L("0〜3秒の範囲で入力してください。") + "\n" + help
            field.selectText(nil)
        }
        return false
    }
}
