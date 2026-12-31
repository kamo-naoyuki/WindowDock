import Foundation

/// What changed in one version, written in `release-notes/<version>.md` with a section per UI language.
/// `scripts/release_notes.py` reads the same format for the update dialog and GitHub.
public struct ReleaseNotes: Equatable {
    /// Nil for `next.md`, the version still in development, which only local builds contain.
    public var version: String?
    /// Whether the notes don't open by themselves after updating, for versions with only small fixes.
    public var isSilent: Bool
    /// List items by language, in the order they are written.
    public var items: [UILanguage: [String]]

    public init(version: String?, isSilent: Bool, items: [UILanguage: [String]]) {
        self.version = version
        self.isSilent = isSilent
        self.items = items
    }

    /// Nil when anything but an optional `silent` line, known `## <language>` headings and `- ` items is found.
    public init?(version: String?, text: String) {
        var isSilent = false
        var items: [UILanguage: [String]] = [:]
        var language: UILanguage?
        for line in text.components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.isEmpty { continue }
            if line == "silent", language == nil {
                isSilent = true
            } else if line.hasPrefix("## ") {
                guard let next = UILanguage(rawValue: String(line.dropFirst(3))), items[next] == nil else { return nil }
                language = next
                items[next] = []
            } else if line.hasPrefix("- "), let language {
                items[language]?.append(String(line.dropFirst(2)))
            } else {
                return nil
            }
        }
        guard !items.isEmpty else { return nil }
        self.init(version: version, isSilent: isSilent, items: items)
    }

    public func items(for language: UILanguage) -> [String] {
        items[language] ?? items[.en] ?? []
    }

    /// Newest first; the version in development comes before every release.
    public static func sorted(_ notes: [ReleaseNotes]) -> [ReleaseNotes] {
        notes.sorted { first, second in
            guard let a = first.version else { return second.version != nil }
            guard let b = second.version else { return false }
            return isVersion(b, before: a)
        }
    }

    public static func isVersion(_ first: String, before second: String) -> Bool {
        first.compare(second, options: .numeric) == .orderedAscending
    }

    /// The notes to open after an update, newest first and including any skipped versions; empty when none should.
    /// - Parameter lastSeen: The version whose launch was last recorded, nil if none was.
    public static func unseen(
        in notes: [ReleaseNotes], current: String, lastSeen: String?, isNewUser: Bool
    ) -> [ReleaseNotes] {
        // Versions before this feature recorded nothing, so their users see only the current version's notes.
        if lastSeen == nil, isNewUser { return [] }
        let unseen = sorted(notes).filter { note in
            guard let version = note.version, !isVersion(current, before: version) else { return false }
            return lastSeen.map { isVersion($0, before: version) } ?? (version == current)
        }
        return unseen.contains { !$0.isSilent } ? unseen : []
    }
}
