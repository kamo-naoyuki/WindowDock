import Foundation
import WindowDockCore

enum ApplicationLanguageChoice: String, CaseIterable {
    case system
    case japanese = "ja"
    case english = "en"
    case chinese = "zh"
    case korean = "ko"
    case spanish = "es"

    var title: String {
        switch self {
        case .system: L("システムの言語に従う")
        case .japanese: "日本語"
        case .english: "English"
        case .chinese: "简体中文"
        case .korean: "한국어"
        case .spanish: "Español"
        }
    }

    var languageOverride: UILanguage? {
        switch self {
        case .system: nil
        case .japanese: .ja
        case .english: .en
        case .chinese: .zh
        case .korean: .ko
        case .spanish: .es
        }
    }
}

struct ApplicationLanguageSettings {
    private static let key = "applicationLanguage"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var choice: ApplicationLanguageChoice {
        guard let value = defaults.string(forKey: Self.key) else { return .system }
        guard let choice = ApplicationLanguageChoice(rawValue: value) else {
            NSLog("WindowDock: Invalid application language preference: %@", value)
            return .system
        }
        return choice
    }

    func setChoice(_ choice: ApplicationLanguageChoice) {
        if choice == .system {
            defaults.removeObject(forKey: Self.key)
        } else {
            defaults.set(choice.rawValue, forKey: Self.key)
        }
    }
}
