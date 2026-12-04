import Foundation

public struct WindowSearchQuery {
    private let text: String

    public init(_ query: String) {
        text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    public var isEmpty: Bool { text.isEmpty }

    public func matches(_ candidate: String) -> Bool {
        isEmpty || candidate.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .localizedStandardContains(text)
    }
}
