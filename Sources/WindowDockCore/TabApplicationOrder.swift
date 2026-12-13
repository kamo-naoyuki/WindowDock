/// Groups each application's tabs at its first occurrence, preserving order within every group.
public enum TabApplicationOrder {
    public static func indices(for applications: [String?]) -> [Int] {
        var groups: [[Int]] = []
        var positions: [String: Int] = [:]
        for (index, application) in applications.enumerated() {
            if let application, let position = positions[application] {
                groups[position].append(index)
            } else {
                if let application { positions[application] = groups.count }
                groups.append([index])
            }
        }
        return groups.flatMap { $0 }
    }

    /// Moves a collapsed icon's entries before its new visible neighbor (or to the end). A nil group is a
    /// standalone tab. Leave other entries in their original order, even when apps' windows were interleaved.
    public static func movingIcon<Group: Equatable>(at source: Int, before neighbor: Int?, groups: [Group?]) -> [Int] {
        func sharesIcon(_ index: Int, with other: Int) -> Bool {
            index == other || (groups[index] != nil && groups[index] == groups[other])
        }
        let moving = groups.indices.filter { sharesIcon($0, with: source) }
        var others = groups.indices.filter { !sharesIcon($0, with: source) }
        var insertion = others.endIndex
        if let neighbor {
            // Its representative need not be the first window behind the neighboring icon.
            insertion = others.prefix { $0 < neighbor }.count
            while insertion > 0, sharesIcon(others[insertion - 1], with: neighbor) { insertion -= 1 }
        }
        others.insert(contentsOf: moving, at: insertion)
        return others
    }
}
