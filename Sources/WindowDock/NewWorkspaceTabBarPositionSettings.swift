import AppKit

@MainActor
struct NewWorkspaceTabBarPositionSettings {
    private static let key = "newWorkspaceTabBarPosition"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var position: TabBarPosition {
        guard let value = defaults.string(forKey: Self.key) else { return .top }
        guard let position = TabBarPosition(rawValue: value) else {
            WindowAccess.logger.error("Invalid new workspace tab bar position: \(value, privacy: .public)")
            return .top
        }
        return position
    }

    func setPosition(_ position: TabBarPosition) {
        defaults.set(position.rawValue, forKey: Self.key)
    }
}
