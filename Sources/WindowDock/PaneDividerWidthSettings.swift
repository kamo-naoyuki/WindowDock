import AppKit
import WindowDockCore

@MainActor
struct PaneDividerWidthSettings {
    static let defaultWidth = Int(PaneLayout.dividerThickness)
    static let pointRange = 2 ... 32
    private static let key = "paneDividerWidth"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var points: CGFloat {
        guard let value = defaults.object(forKey: Self.key) else { return CGFloat(Self.defaultWidth) }
        guard let width = value as? Int, Self.pointRange.contains(width) else {
            WindowAccess.logger.error("Invalid pane divider width: \(String(describing: value), privacy: .public)")
            return CGFloat(Self.defaultWidth)
        }
        return CGFloat(width)
    }

    @discardableResult
    func setPoints(_ points: Int) -> Bool {
        guard Self.pointRange.contains(points) else { return false }
        defaults.set(points, forKey: Self.key)
        return true
    }

    private func save(pointsText: String) -> Bool {
        let text = pointsText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            defaults.removeObject(forKey: Self.key)
            return true
        }
        guard let points = Int(text) else { return false }
        return setPoints(points)
    }

    func edit() -> Bool {
        let alert = NSAlert()
        alert.messageText = L("ペインの境界の幅（ポイント）")
        let help = L(
            "2〜32ポイントで設定できます。空欄で保存すると既定値 %@ ポイントに戻ります。",
            String(Self.defaultWidth)
        )
        alert.informativeText = help
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = defaults.object(forKey: Self.key) == nil ? "" : String(Int(points))
        field.setAccessibilityLabel(alert.messageText)
        alert.accessoryView = field
        alert.addButton(withTitle: L("保存"))
        alert.addButton(withTitle: L("キャンセル"))
        alert.window.initialFirstResponder = field
        while alert.runModal() == .alertFirstButtonReturn {
            if save(pointsText: field.stringValue) { return true }
            alert.informativeText = L("2〜32の整数で入力してください。") + "\n" + help
            field.selectText(nil)
        }
        return false
    }
}
