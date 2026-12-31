import Foundation

public enum UILanguage: String, CaseIterable {
    case ja, en, zh, ko, es

    /// An explicit app language takes precedence; otherwise, use the first supported preferred language.
    public static func resolve(preferred: [String], languageOverride: UILanguage? = nil) -> UILanguage {
        if let languageOverride { return languageOverride }
        for id in preferred {
            let code = id.lowercased()
            if code.hasPrefix("ja") { return .ja }
            if code.hasPrefix("en") { return .en }
            if code.hasPrefix("zh") { return .zh }
            if code.hasPrefix("ko") { return .ko }
            if code.hasPrefix("es") { return .es }
        }
        return .en
    }
}
