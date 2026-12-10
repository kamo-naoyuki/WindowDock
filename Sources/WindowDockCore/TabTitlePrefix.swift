/// Keeps the distinguishing part of related tab names visible when their full names do not fit.
public enum TabTitlePrefix {
    /// The longest shared prefix for each title that still leaves a differing part in both names.
    /// A prefix ends where a word does, so letters or digits that happen to match, like "202" in "2025" and
    /// "202608", don't count.
    public static func sharedPrefixes(in titles: [String]) -> [String: String] {
        var matches: [String: String] = [:]
        var groups = [Set(titles).map { $0[...] }]
        while let suffixes = groups.popLast() {
            guard suffixes.count > 1, let first = suffixes.first else { continue }
            var branches = Dictionary(grouping: suffixes, by: \.first)
            branches.removeValue(forKey: nil) // A title ending here has no differing part.
            if branches.count > 1 {
                let prefix = wordPrefix(first.base[..<first.startIndex], followedBy: branches.keys.compactMap { $0 })
                if prefix.count > 2 {
                    let shared = String(prefix)
                    for suffix in suffixes where !suffix.isEmpty { matches[suffix.base] = shared }
                }
            }
            for branch in branches.values where branch.count > 1 {
                groups.append(branch.map { $0.dropFirst() })
            }
        }
        return matches
    }

    /// Cuts `prefix` back to the last point where a word ends before every character that can follow it.
    private static func wordPrefix(_ prefix: Substring, followedBy next: [Character]) -> Substring {
        var end = prefix.endIndex
        var following = next
        while end > prefix.startIndex {
            let last = prefix[prefix.index(before: end)]
            if following.allSatisfy({ endsWord(last, before: $0) }) { break }
            following = [last]
            end = prefix.index(before: end)
        }
        return prefix[..<end]
    }

    /// Spaces and punctuation separate words, as do changes between digits, Latin-like letters and CJK letters.
    private static func endsWord(_ character: Character, before next: Character) -> Bool {
        func wordKind(_ character: Character) -> Int? {
            if character.isNumber { return 0 }
            guard character.isLetter else { return nil }
            return (character.unicodeScalars.first?.value ?? 0) >= 0x2E80 ? 2 : 1
        }
        guard let kind = wordKind(character), let nextKind = wordKind(next) else { return true }
        return kind != nextKind
    }

    /// Removes only as much as needed, leaving at least two shared characters before the differing part.
    public static func fittedTitle(
        _ title: String, prefix: String, fits: (Substring) -> Bool
    ) -> Substring {
        guard prefix.count > 2, title.hasPrefix(prefix), !fits(title[...]) else { return title[...] }
        let starts = Array(title.indices.prefix(prefix.count - 1))
        var lower = 1
        var upper = starts.count - 1
        while lower < upper {
            let middle = (lower + upper) / 2
            if fits(title[starts[middle]...]) {
                upper = middle
            } else {
                lower = middle + 1
            }
        }
        return title[starts[lower]...]
    }
}
