/// Where a window is among macOS Spaces (desktops and full-screen Spaces) relative to the workspace that holds it.
public enum SpacePlacement: Equatable {
    /// On the workspace's Space.
    case same
    /// On another display's shown Space while the workspace's Space is shown too, e.g. dragged to another display
    /// whose Spaces are separate.
    case beside
    /// On a Space that isn't shown along with the workspace, so the window can't be seen in it.
    case elsewhere

    /// The placement of a window on `window` Spaces when the workspace is on `workspace` Spaces and the displays
    /// show `shown`, or nil when either set is unknown (empty), e.g. while the window is minimized or its app hidden.
    public static func of(window: Set<UInt64>, workspace: Set<UInt64>, shown: Set<UInt64>) -> SpacePlacement? {
        guard !window.isEmpty, !workspace.isEmpty else { return nil }
        if !window.isDisjoint(with: workspace) { return .same }
        return window.isDisjoint(with: shown) || workspace.isDisjoint(with: shown) ? .elsewhere : .beside
    }
}
