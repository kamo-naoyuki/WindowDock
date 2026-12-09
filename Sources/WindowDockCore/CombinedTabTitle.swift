import CoreGraphics

/// The title of a tab that combines several windows, such as "Mail|Safari".
public enum CombinedTabTitle {
    public static let separator = "|"

    public static func joined(_ names: [String]) -> String {
        names.joined(separator: separator)
    }

    /// Shares the space left after icons and separators, keeping shorter names whole when possible.
    public static func fittedWidths(_ widths: [CGFloat], available: CGFloat) -> [CGFloat] {
        var remaining = max(0, available)
        var limits = widths
        for (rank, index) in widths.indices.sorted(by: { widths[$0] < widths[$1] }).enumerated() {
            limits[index] = min(widths[index], remaining / CGFloat(widths.count - rank))
            remaining -= limits[index]
        }
        return limits
    }
}
