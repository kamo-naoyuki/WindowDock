/// Keeps the distinguishing part of related tab names visible when their full names do not fit.
public enum TabTitlePrefix {
    public static func sharedPrefix(in titles: [String]) -> String {
        guard titles.count > 1, var prefix = titles.first else { return "" }
        for title in titles.dropFirst() {
            prefix = String(zip(prefix, title).prefix { $0.0 == $0.1 }.map(\.0))
            if prefix.count <= 2 { return "" }
        }
        guard titles.allSatisfy({ $0.count > prefix.count }) else { return "" }
        return prefix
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
