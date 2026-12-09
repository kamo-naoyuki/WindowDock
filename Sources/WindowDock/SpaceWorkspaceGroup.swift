import AppKit
import WindowDockCore

/// A workspace and the workspaces standing in for it on other desktops. A window on another desktop can't be shown
/// in the workspace's panes, so each other desktop holding some of its windows gets a workspace of its own when it
/// is shown. They share the tabs (the same windows in the same order, pinned alike) while each one's panes show the
/// windows on its desktop. One whose desktop no longer holds any of the windows closes by itself; closing any of them
/// closes the workspace.
@MainActor
final class SpaceWorkspaceGroup {
    /// The workspace the user opened, which is listed, saved and restored.
    private(set) weak var primary: WorkspaceController?
    /// The workspaces on other desktops, by the desktop each was made for.
    private(set) var members: [UInt64: WorkspaceController] = [:]
    /// Makes a workspace for another desktop, set up like the primary one but not listed; nil if none can be made.
    var makeWorkspace: (() -> WorkspaceController?)?
    var windowServerWindows: () throws -> [WindowServerWindow] = WindowAccess.windowServerWindows
    var moveToSpace: (NSWindow, UInt64) throws -> Void = WindowAccess.moveWindowToSpace
    private var syncing = false
    private var routing = false
    private var refreshing = false
    private var reportedQueryFailure = false
    /// The desktops windows and workspaces were last seen on: a minimized window, or one of a hidden app or an ordered
    /// out workspace, is on none.
    private var lastWindowSpaces: [UUID: Set<UInt64>] = [:]
    private var lastWorkspaceSpaces: [ObjectIdentifier: Set<UInt64>] = [:]

    init(primary: WorkspaceController) {
        self.primary = primary
    }

    /// The primary workspace first, then the others by desktop.
    var workspaces: [WorkspaceController] {
        (primary.map { [$0] } ?? []) + members.keys.sorted().compactMap { members[$0] }
    }

    func contains(_ controller: WorkspaceController) -> Bool {
        workspaces.contains { $0 === controller }
    }

    /// The workspace of the group shown on the current desktop, if any.
    var workspaceOnActiveDesktop: WorkspaceController? {
        workspaces.first { !$0.quitting && $0.window.isVisible && $0.window.isOnActiveSpace }
    }

    /// The workspace whose desktop holds the window of `id`, preferring the one on the current desktop.
    func workspace(holding id: UUID) -> WorkspaceController? {
        let holding = workspaces.filter {
            !$0.quitting && $0.session.managedByID[id] != nil && !$0.session.windowsOnOtherSpaces.contains(id)
        }
        return holding.first { $0.window.isVisible && $0.window.isOnActiveSpace } ?? holding.first
    }

    /// Passes a change of `source`'s tabs on to the other workspaces of the group.
    func tabsDidChange(in source: WorkspaceController) {
        guard !syncing, !members.isEmpty, contains(source) else { return }
        syncing = true
        defer { syncing = false }
        for workspace in workspaces where workspace !== source && !workspace.quitting {
            workspace.session.matchSharedWindows(with: source.session)
        }
    }

    /// Shows a window of the tabs in the workspace on its desktop, which switches to that desktop.
    /// Returns false when no other workspace of the group has the window on its desktop.
    func show(_ id: UUID, from source: WorkspaceController) -> Bool {
        guard !routing, let target = workspaces.first(where: {
            $0 !== source && !$0.quitting && $0.session.managedByID[id] != nil
                && !$0.session.windowsOnOtherSpaces.contains(id)
        }) else { return false }
        routing = true
        defer { routing = false }
        target.session.select(id, activate: true)
        return true
    }

    /// Checks which desktops the windows are on: the primary workspace hides while none are on its desktop, a shown
    /// desktop holding some of them gets a workspace, and a workspace whose desktop holds none closes.
    func refresh() {
        guard !refreshing, let primary, !primary.quitting else { return }
        refreshing = true
        defer { refreshing = false }
        let session = primary.session
        guard !session.windows.isEmpty else { return closeMembers() }
        let windows = session.windows.compactMap { managed -> (id: UUID, number: CGWindowID)? in
            session.access.windowID(managed.candidate.element).map { (managed.id, $0) }
        }
        guard !windows.isEmpty else { return }
        let placed = workspaces.filter { !$0.quitting && $0.window.windowNumber > 0 }
        let numbers = placed.map { CGWindowID($0.window.windowNumber) }
        let snapshot: WindowSpaceSnapshot
        do {
            snapshot = try session.access.spaceSnapshot(numbers + windows.map(\.number))
            reportedQueryFailure = false
        } catch {
            if !reportedQueryFailure {
                WindowAccess.logger.error(
                    "Could not read Space membership of workspaces: \(error.localizedDescription, privacy: .public)"
                )
                reportedQueryFailure = true
            }
            return
        }
        lastWindowSpaces = lastWindowSpaces.filter { session.managedByID[$0.key] != nil }
        for window in windows {
            if let spaces = snapshot.windows[window.number], !spaces.isEmpty { lastWindowSpaces[window.id] = spaces }
        }
        lastWorkspaceSpaces = lastWorkspaceSpaces.filter { key in placed.contains { ObjectIdentifier($0) == key.key } }
        for (workspace, number) in zip(placed, numbers) {
            if let spaces = snapshot.windows[number], !spaces.isEmpty {
                lastWorkspaceSpaces[ObjectIdentifier(workspace)] = spaces
            }
        }
        // A window whose number can't be read now stays where it was last seen.
        let windowSpaces = session.windows.map { lastWindowSpaces[$0.id] ?? [] }
        let workspaceSpaces = placed.map { lastWorkspaceSpaces[ObjectIdentifier($0)] ?? [] }
        for index in SpaceWorkspaceGroupLayout.workspacesToClose(windows: windowSpaces, workspaces: workspaceSpaces) {
            close(placed[index])
        }

        var onScreen: [WindowServerWindow]?
        func visibleWindows() -> [WindowServerWindow] {
            if let onScreen { return onScreen }
            do {
                onScreen = try windowServerWindows().filter { $0.layer == 0 }
            } catch {
                WindowAccess.logger.error(
                    "Could not read windows for workspaces on desktops: \(error.localizedDescription, privacy: .public)"
                )
                onScreen = []
            }
            return onScreen ?? []
        }
        let primarySpaces = workspaceSpaces.first ?? []
        // Currently known desktops only: a minimized window, or one of a hidden app, may come back on the primary's.
        let current = windows.map { snapshot.windows[$0.number] ?? [] }
        if !primary.suspended, !primary.window.isMiniaturized, !primarySpaces.isEmpty {
            let local = Set(windows.indices.filter { !current[$0].isDisjoint(with: primarySpaces) }.map {
                windows[$0].number
            })
            if local.isEmpty, windows.count == session.windows.count, current.allSatisfy({ !$0.isEmpty }) {
                primary.holdOffDesktop(true)
            } else if !local.isEmpty, primary.window.holdsOrderedOut, !primarySpaces.isDisjoint(with: snapshot.shown),
                      // The reported current desktop changes before the switch shows it; ordering the workspace in
                      // before then would switch back to it.
                      visibleWindows().contains(where: { local.contains($0.id) }) {
                primary.holdOffDesktop(false)
            }
        }

        let remaining = workspaces.filter { !$0.quitting && $0.window.windowNumber > 0 }
        let needed = SpaceWorkspaceGroupLayout.spacesNeedingWorkspace(
            windows: current,
            workspaces: remaining.map { lastWorkspaceSpaces[ObjectIdentifier($0)] ?? [] },
            shown: snapshot.shownDesktops
        )
        for space in needed {
            // The reported current desktop changes before the switch shows it; ordering a workspace in on a desktop
            // that isn't shown would switch to it.
            let onSpace = Set(windows.indices.filter { current[$0].contains(space) }.map { windows[$0].number })
            guard let front = visibleWindows().first(where: { onSpace.contains($0.id) }),
                  let frontID = windows.first(where: { $0.number == front.id })?.id
            else { continue }
            open(on: space, showing: frontID)
        }
        updateSharing()
    }

    /// Makes the workspace for `space`, over the primary's frame, showing `id` in its pane.
    private func open(on space: UInt64, showing id: UUID) {
        guard let primary, members[space] == nil, let member = makeWorkspace?() else { return }
        member.join(self)
        member.window.setFrame(primary.window.frame, display: false)
        do {
            try moveToSpace(member.window, space)
        } catch {
            WindowAccess.logger.error(
                "Could not place a workspace on its desktop: \(error.localizedDescription, privacy: .public)"
            )
            member.finishClosing()
            return
        }
        members[space] = member
        lastWorkspaceSpaces[ObjectIdentifier(member)] = [space]
        member.session.sharesTabsAcrossDesktops = true
        syncing = true
        member.session.matchSharedWindows(with: primary.session)
        syncing = false
        member.window.orderFrontRegardless()
        member.session.select(id)
    }

    private func updateSharing() {
        let sharing = !members.isEmpty
        for workspace in workspaces where workspace.session.sharesTabsAcrossDesktops != sharing {
            workspace.session.sharesTabsAcrossDesktops = sharing
        }
    }

    /// Closes a workspace on another desktop without putting its windows back: the others still hold them.
    private func close(_ member: WorkspaceController) {
        guard member !== primary else { return }
        memberDidClose(member)
        if !member.quitting { member.finishClosing() }
    }

    /// Forgets a workspace on another desktop that is closing.
    func memberDidClose(_ member: WorkspaceController) {
        guard let space = members.first(where: { $0.value === member })?.key else { return }
        members.removeValue(forKey: space)
        lastWorkspaceSpaces.removeValue(forKey: ObjectIdentifier(member))
        updateSharing()
    }

    /// Closes the workspaces on other desktops, e.g. as the primary one closes.
    func closeMembers() {
        workspaces.filter { $0 !== primary }.forEach(close)
    }
}
