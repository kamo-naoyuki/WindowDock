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
}
