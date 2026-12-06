import AppKit

enum NewTabInsertionPosition: String, CaseIterable {
    case end
    case afterSelected

    var title: String {
        switch self {
        case .end: "タブバーの末尾"
        case .afterSelected: "選択中のタブの右"
        }
    }
}

@MainActor
struct NewTabInsertionSettings {
    private static let key = "newTabInsertionPosition"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var position: NewTabInsertionPosition {
        guard let value = defaults.string(forKey: Self.key) else { return .end }
        guard let position = NewTabInsertionPosition(rawValue: value) else {
            WindowAccess.logger.error("Invalid new tab insertion position: \(value, privacy: .public)")
            return .end
        }
        return position
    }

    func setPosition(_ position: NewTabInsertionPosition) {
        defaults.set(position.rawValue, forKey: Self.key)
    }
}
