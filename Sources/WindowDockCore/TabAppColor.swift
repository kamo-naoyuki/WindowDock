/// Picks a palette color for each application with tabs in a tab bar, so each app's tabs share a color.
public enum TabAppColor {
    /// The color an application gets when no other application in the tab bar already has it.
    /// It is derived from the application's identifier, so it stays the same across launches.
    public static func preferredIndex(for application: String, paletteCount: Int) -> Int {
        guard paletteCount > 0 else { return 0 }
        // FNV-1a: Swift's own hashing is seeded per process.
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in application.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return Int(hash % UInt64(paletteCount))
    }

    /// Palette indices for the applications, in tab order. An application keeps the color it already had; one new to
    /// the tab bar takes its preferred color, or the next one no other application has while any is left.
    /// Applications no longer listed are dropped.
    public static func assign(_ applications: [String], keeping previous: [String: Int] = [:],
                              paletteCount: Int) -> [String: Int] {
        guard paletteCount > 0 else { return [:] }
        var seen = Set<String>()
        let ordered = applications.filter { seen.insert($0).inserted }
        var colors: [String: Int] = [:]
        for application in ordered {
            if let index = previous[application], (0 ..< paletteCount).contains(index) {
                colors[application] = index
            }
        }
        var used = Set(colors.values)
        for application in ordered where colors[application] == nil {
            let preferred = preferredIndex(for: application, paletteCount: paletteCount)
            let index = (0 ..< paletteCount).map { (preferred + $0) % paletteCount }
                .first { !used.contains($0) } ?? preferred
            colors[application] = index
            used.insert(index)
        }
        return colors
    }
}
