import AppKit

@MainActor
struct TabBarHideDelaySettings {
    static let defaultPointerDelay: TimeInterval = 0.8
    static let defaultTemporaryRevealDelay: TimeInterval = 1.5
    private static let key = "tabBarHideDelay"
    private static let format = FloatingPointFormatStyle<Double>.number.grouping(.never)
        .precision(.significantDigits(1 ... 17))
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var seconds: TimeInterval? {
        guard let value = defaults.object(forKey: Self.key) else { return nil }
        guard let delay = value as? Double, delay.isFinite, delay >= 0 else {
            WindowAccess.logger.error("Invalid tab bar hide delay: \(String(describing: value), privacy: .public)")
            return nil
        }
        return delay
    }

    private func save(secondsText: String) -> Bool {
        let text = secondsText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            defaults.removeObject(forKey: Self.key)
        } else {
            guard let delay = text.wholeMatch(of: Self.format)?.output, delay.isFinite, delay >= 0 else { return false }
            defaults.set(delay, forKey: Self.key)
        }
        return true
    }

    func edit() -> Bool {
        let alert = NSAlert()
        alert.messageText = L("タブバーを隠すまでの秒数")
        let help = L(
            "空欄で保存すると、ポインタが離れてから%@秒、タブ切り替え後は%@秒で隠れます。",
            Self.defaultPointerDelay.formatted(Self.format), Self.defaultTemporaryRevealDelay.formatted(Self.format)
        )
        alert.informativeText = help
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = seconds?.formatted(Self.format) ?? ""
        field.setAccessibilityLabel(alert.messageText)
        alert.accessoryView = field
        alert.addButton(withTitle: L("保存"))
        alert.addButton(withTitle: L("キャンセル"))
        alert.window.initialFirstResponder = field
        while alert.runModal() == .alertFirstButtonReturn {
            if save(secondsText: field.stringValue) { return true }
            alert.informativeText = L("0以上の秒数を入力してください。") + "\n" + help
            field.selectText(nil)
        }
        return false
    }
}
