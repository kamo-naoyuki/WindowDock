/// Where the workspaces sharing one workspace's tabs belong: the workspace itself, and one on each other desktop
/// that holds some of its windows. Each is given as the desktops (Spaces) it is on, empty when unknown.
public enum SpaceWorkspaceGroupLayout {
    /// The shown desktops that hold some of the `windows` but none of the `workspaces`: each needs a workspace.
    /// None does while the first workspace's desktop is unknown or shown: windows on another display's shown desktop
    /// then stay that workspace's own.
    public static func spacesNeedingWorkspace(
        windows: [Set<UInt64>], workspaces: [Set<UInt64>], shown: Set<UInt64>
    ) -> [UInt64] {
        guard let first = workspaces.first, !first.isEmpty, first.isDisjoint(with: shown) else { return [] }
        let held = windows.reduce(into: Set<UInt64>()) { $0.formUnion($1) }
        let covered = workspaces.reduce(into: Set<UInt64>()) { $0.formUnion($1) }
        return held.intersection(shown).subtracting(covered).sorted()
    }

    /// The indices of the workspaces after the first that should close: those on a desktop that holds none of the
    /// `windows`, and those on the desktop of a workspace before them. Workspaces on unknown desktops stay.
    public static func workspacesToClose(windows: [Set<UInt64>], workspaces: [Set<UInt64>]) -> [Int] {
        var claimed = workspaces.first ?? []
        var closing: [Int] = []
        for index in workspaces.indices.dropFirst() {
            let spaces = workspaces[index]
            guard !spaces.isEmpty else { continue }
            if !spaces.isDisjoint(with: claimed) || !windows.contains(where: { !$0.isDisjoint(with: spaces) }) {
                closing.append(index)
            } else {
                claimed.formUnion(spaces)
            }
        }
        return closing
    }
}
