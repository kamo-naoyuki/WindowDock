import AppKit
import SwiftUI
import WindowDockCore

/// One workspace: a workspace window together with the session that manages its registered windows.
@MainActor
final class WorkspaceController: NSObject, NSWindowDelegate, NSMenuDelegate {
    let session: WindowSession
    let window: WorkspaceWindow
    private let workspace = WorkspaceChromeView(frame: .zero)
    private var picker: WindowPicker?
    private struct RestorePrompt {
        let id = UUID()
        let workspace: SavedWorkspace
        let excluding: [WindowCandidate]
        let completion: ([WindowCandidate]) -> Void
    }
    private struct ManagedWindowDrag {
        let id: UUID
        let element: AXUIElement
        let windowID: CGWindowID
        let processID: pid_t
        let startFrame: CGRect
        let startWindowServerFrame: CGRect
        let workspaceFrame: NSRect
        let followerFrames: [UUID: CGRect]
        let pane: CGRect
        let workspaceContent: CGRect
        /// The resize or divider move applied while the mouse is still down.
        var liveInteraction: ManagedWindowInteraction?
        /// Whether the WindowServer last listed the window in front of the workspace; nil until it was checked.
        var inFrontOfWorkspace: Bool?
        /// Whether the press was inside the window away from its resize edges, e.g. on its title bar to move it.
        var pressedInside = false
    }
    /// A shown window's shape before macOS tiled it. Dragging the window by its title bar makes macOS give it back the
    /// size it had, and its workspace then gets back its own.
    private struct UntiledShape {
        let windowSize: CGSize
        let workspaceSize: NSSize
        /// The window's pane origin from the workspace's top-left, in Accessibility coordinates.
        let paneOffset: CGVector
    }

    private var restorePrompt: RestorePrompt? {
        didSet { autoGrouping?.refresh() }
    }
    private var managedWindowDrag: ManagedWindowDrag? {
        didSet {
            guard managedWindowDrag == nil, !workspace.concealedGridCells.isEmpty else { return }
            workspace.concealedGridCells = []
            workspace.refreshCoverage()
        }
    }
    /// A window that was resized with the mouse, left out of syncing until its app finishes resizing it.
    private var settlingManagedWindowID: UUID?
    /// A zoomed window that is maximizing its workspace: it already fills the screen, so it is left out of syncing
    /// during the workspace's zoom animation, which would otherwise shrink it back into its old pane first.
    private var zoomLeaderID: UUID?
    /// Shown windows that macOS tiled, e.g. after they were dropped on a screen edge, and whose workspace took the tile.
    private var tiledManagedWindows: [UUID: UntiledShape] = [:]
    /// A shown window just released after a move: macOS tiles a window dropped on a screen edge after the release.
    /// `frame` is the window's frame when it was last checked, to tell whether macOS is still animating it.
    private var releasedManagedWindowMove: (id: UUID, untiled: UntiledShape, deadline: TimeInterval, frame: CGRect)?
    private var pendingSpaceTransferRollback: (drag: ManagedWindowDrag, deadline: TimeInterval)?
    private static let releasedManagedWindowTileInterval: TimeInterval = 3
    private static let spaceTransferRollbackInterval: TimeInterval = 2
    /// Presses this close to a window's edges can resize it rather than move it.
    private static let windowResizeMargin: CGFloat = 8
    /// Set while the user moves, resizes or maximizes the workspace itself, which its windows follow.
    private var workspaceFrameInteractionActive = false
    private var workspaceFrameInteractionStartFrame: CGRect?
    /// Until then, managed windows' frames can still be busy apps catching up with the workspace's own change.
    private var workspaceFrameSettleDeadline: TimeInterval = 0
    private static let workspaceFrameSettleInterval: TimeInterval = 1.5
    private var managedWindowFollowThrottle = ManagedWindowFollowThrottle(framesPerSecond: 60)
    private var managedWindowFollowFlushScheduled = false
    private var lastManagedWindowFollowFrame: CGRect?
    var liveFollowWindowServerSamples: ([CGWindowID]) throws -> [WindowServerWindow] = WindowAccess
        .windowServerWindows(withIDs:)
    var liveWindowMover: LiveWindowMover
    private var liveFollowGeneration: UInt64?
    private var liveFollowFrames: [UUID: CGRect] = [:]
    private var liveFollowLeaderFrame: CGRect?
    private var liveFollowSampledGeneration: UInt64?
    private var liveFollowSampledFrames: [CGWindowID: WindowServerWindow] = [:]
    /// AX-acknowledged positions avoid a WindowServer query on every live coverage refresh.
    private var liveFollowAcknowledgedFrames: [CGWindowID: WindowServerWindow] = [:]
    private var liveFollowCoverageRefreshThrottle = LiveFollowCoverageRefreshThrottle()
    private var reportedLiveFollowWriteFailure = false
    /// Set while the workspace frame and its panes change together, so windows are synced once at the end.
    private var deferringWorkspaceSync = false
    private var reportedManagedWindowDragSamplingFailure = false
    private var startPages: [UUID: NSHostingView<NewTabPage>] = [:]
    private var tabPreviewTask: Task<Void, Never>?
    private var tabPreviewMonitorTask: Task<Void, Never>?
    private var tabHoverSwitchTask: Task<Void, Never>?
    private var tabHoverSwitchPolicy = TabHoverSwitchPolicy()
    private var switchesTabsOnHover = false
    private var showsTabHoverPreview = true
    private var tabHoverPreviewDelay = TabPreviewSettings.defaultDelay
    private var tabHoverSwitchDelay = TabHoverSwitchDelaySettings.defaultDelay
    private var showsNumberedTabHints = false
    let tabOverview = TabOverviewPanel()
    private var tabOverviewTimer: Timer?
    /// Set once a key or a choice ended the overview; it stays closed until Control+Shift is released.
    private var tabOverviewDismissed = false
    var showsTabOverview = true
    var tabOverviewDelay: TimeInterval = KeyboardShortcutConfiguration.defaultTabOverviewDelay
    private var tabIDs: [UUID] { session.tabIDs }
    /// The tab bar's entries: tabs and combined tabs.
    private var tabEntries: [UUID] { session.tabEntries }
    private var windowObservers: [pid_t: WindowEventObserver] = [:]
    /// This workspace and the ones standing in for it on other desktops, sharing its tabs.
    private(set) lazy var spaceGroup = SpaceWorkspaceGroup(primary: self)
    /// Whether this workspace stands in on another desktop for the one the user opened.
    var isSpaceMember: Bool { spaceGroup.primary !== self }
    private var spaceGroupLastRefresh: TimeInterval = -.infinity
    private var spaceChangeRefreshes: [DispatchWorkItem] = []
    private var windowRaisePending = false
    private var windowRaiseScheduled = false
    private var tabBarHoverStart: TimeInterval?
    private var autoHiddenTabBarRevealDelay = TabBarRevealDelaySettings.defaultDelay
    private var tabBarLastActive: TimeInterval = 0
    private var tabBarLastTemporaryReveal: TimeInterval = -.infinity
    var tabBarHideDelay: TimeInterval?
    private var isToolbarMenuOpen = false
    /// When a focus handoff was requested; activation can complete well after the request.
    private var windowFocusRequest: TimeInterval?
    private var coverageGeneration = 0
    private(set) var suspended = false {
        didSet { if oldValue != suspended { autoGrouping?.refresh() } }
    }
    private(set) var autoHideTabs = false
    var quitting = false {
        didSet {
            if quitting {
                spacePlacementTimer?.invalidate()
                spacePlacementTimer = nil
                hideTabOverview()
                if isSpaceMember { spaceGroup.memberDidClose(self) } else { spaceGroup.closeMembers() }
            }
            if oldValue != quitting { autoGrouping?.refresh() }
        }
    }
    /// Apps whose new windows this workspace collects automatically.
    var autoGroupBundleIDs: [String] = [] {
        didSet {
            guard oldValue != autoGroupBundleIDs else { return }
            autoGroupPage.bundleIDs = autoGroupBundleIDs
            autoGrouping?.refresh()
            scheduleEmptyWorkspaceDeletion()
        }
    }
    weak var autoGrouping: AutoGroupCoordinator? {
        didSet { autoGroupPage.isAvailable = autoGrouping != nil }
    }
    let autoGroupPage = AutoGroupPageModel()
    var isRestoring: Bool { restorePrompt != nil }
    /// Automatic grouping pauses while the workspace is hidden, minimized or asking which windows to restore.
    var acceptsAutomaticWindows: Bool {
        !quitting && !suspended && restorePrompt == nil && !window.isMiniaturized
    }
    var deletesWhenEmpty = false {
        didSet { scheduleEmptyWorkspaceDeletion() }
    }
    private var hasContainedWindows = false
    private var emptyDeletionScheduled = false
    var managedWindowMoveAction: ManagedWindowMoveAction = .returnToPane {
        didSet {
            if oldValue != managedWindowMoveAction {
                endLiveFollowMove(waitForPendingWrites: false)
                managedWindowDrag = nil
                settlingManagedWindowID = nil
                tiledManagedWindows.removeAll()
                releasedManagedWindowMove = nil
            }
            if managedWindowMoveAction == .nothing {
                displacedWindowTimer?.invalidate()
                displacedWindowTimer = nil
            }
        }
    }
    var returnsDisplacedWindows: Bool {
        get { managedWindowMoveAction != .nothing }
        set { managedWindowMoveAction = newValue ? .returnToPane : .nothing }
    }
    var returnsFullScreenWindows = false {
        didSet {
            if !returnsFullScreenWindows {
                fullScreenExitTimer?.invalidate()
                fullScreenExitTimer = nil
            }
        }
    }

    var name: String {
        didSet {
            window.title = name
            workspace.setWorkspaceName(name)
            if !isSpaceMember { spaceGroup.members.values.forEach { $0.name = name } }
        }
    }
    var onClose: ((WorkspaceController) -> Void)?
    var onRename: ((WorkspaceController) -> Void)?
    var tabSearchItems: () -> [WindowSearchItem] = { [] }
    var onSessionChange: ((WorkspaceController) -> Void)?
    var onDelete: ((WorkspaceController) -> Void)?
    var onAutoDelete: ((WorkspaceController) -> Void)?
    var onTabDragBegin: ((UUID, String, NSButton) -> Void)?
    var onTabDragMove: ((String, NSPasteboard, NSButton, NSPoint) -> Void)? {
        didSet { workspace.onTabDragMove = onTabDragMove }
    }
    var onTabDragEnd: ((String, NSPasteboard, NSPoint, Bool) -> Void)?
    var acceptsExternalTab: ((String, NSButton?) -> Bool)?
    var onExternalTabDrop: ((String, NSButton?, Int?, Int?) -> Bool)?
    /// The workspaces a tab can be sent to from its menu, and the send itself (nil makes a new workspace).
    var tabSendDestinations: (() -> [WorkspaceController])?
    var onSendTab: ((UUID, WorkspaceController?) -> Void)?
    /// Whether another workspace already manages the candidate window.
    var isRegisteredElsewhere: ((WindowCandidate) -> Bool)?
    private let audio: AudioPlaybackMonitor
    /// Off, tabs ask the monitor nothing, so it doesn't read browser tab strips for them either.
    private(set) var showsAudioIndicators = true

    private func isPlayingAudio(_ candidate: WindowCandidate) -> Bool {
        showsAudioIndicators && audio.isPlaying(candidate)
    }

    init(name: String, access: WindowAccessClient = WindowAccessClient(), audio: AudioPlaybackMonitor? = nil) {
        self.name = name
        session = WindowSession(access: access)
        liveWindowMover = LiveWindowMover(setPosition: access.setPosition)
        self.audio = audio ?? .shared
        window = WorkspaceWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()
        buildWindow()
        wireSession()
        NotificationCenter.default.addObserver(
            self, selector: #selector(audioPlaybackChanged), name: AudioPlaybackMonitor.didChange, object: self.audio
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(activeSpaceDidChange), name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
        self.audio.start()
    }

    // MARK: Setup

    private func buildWindow() {
        window.title = name
        workspace.setWorkspaceName(name)
        // The selected window normally keeps its own application active.
        window.allowsToolTipsWhenApplicationIsInactive = true
        window.minSize = NSSize(width: 720, height: 480)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = workspace
        // Lets Stage Manager show the workspace in the set of whichever app owns the window shown over it.
        window.collectionBehavior = [.fullScreenNone, .canJoinAllApplications]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // Server-side titlebar dragging bypasses the pre-move transparency mask.
        window.isMovable = false
        window.tabbingMode = .disallowed
        window.delegate = self
        window.center()
    }

    private func wireChrome(_ chrome: WorkspaceChromeView) {
        chrome.addButton.target = self
        chrome.addButton.action = #selector(newTab)
        chrome.permissionButton.target = self
        chrome.permissionButton.action = #selector(openPermission)
        chrome.autoGroupMenuItems = { [weak self] tab in self?.autoGroupMenuItems(forTab: tab) ?? [] }
        chrome.sendTabMenuItem = { [weak self] tab in self?.sendTabMenuItem(forTab: tab) }
        chrome.workspaceMenu = { [weak self] in self?.workspaceMenu() ?? NSMenu() }
        chrome.onGridChange = { [weak self] in self?.session.setGrid($0) }
        chrome.splitRestriction = { [weak self] index, axis in
            guard let self else { return .layout }
            return self.session.splitRestriction(at: index, axis: axis, currentLayout: self.workspace.stage.paneLayout)
        }
        chrome.onSplitPane = { [weak self] index, axis in
            self?.splitPane(at: index, axis: axis)
        }
        chrome.onEqualizePane = { [weak self] index in
            guard let self else { return }
            if self.session.customLayout != nil {
                self.session.equalizePaneSplit(at: index)
            } else if self.workspace.stage.equalizeGrid() {
                self.session.realign(raiseWindows: false)
            }
        }
        chrome.onClosePane = { [weak self] index in
            guard let self else { return }
            self.session.closePane(at: index, currentLayout: self.workspace.stage.paneLayout)
        }
        chrome.isPanePinned = { [weak self] in self?.session.isPanePinned($0) ?? false }
        chrome.onTogglePanePin = { [weak self] index in
            guard let self else { return }
            self.session.setPanePinned(!self.session.isPanePinned(index), at: index)
        }
        chrome.paneForTab = { [weak self] tab in
            guard let self, self.tabEntries.indices.contains(tab) else { return nil }
            return self.session.cellIndex(for: self.tabEntries[tab])
        }
        chrome.onReleaseTabs = { [weak self] request in
            guard let self else { return }
            for id in request.ids { self.session.remove(id, closeWindow: request.closeWindows) }
        }
        chrome.onSetTabPinned = { [weak self] id, pinned in
            guard let self else { return }
            self.session.setTabPinned(pinned, for: id)
        }
        chrome.onSelectTab = { [weak self] id in self?.session.select(id, activate: true) }
        chrome.onRenameTab = { [weak self] id in self?.renameTab(id) }
        chrome.onResetTabName = { [weak self] id in self?.session.setCustomTabName(nil, for: id) }
        chrome.canPlaceTabInPane = { [weak self] id in
            self.map { !$0.session.windowsOnOtherSpaces.contains(id) } ?? true
        }
        chrome.onMoveTab = { [weak self] tab, cell in
            guard let self, self.tabEntries.indices.contains(tab) else { return }
            self.session.moveWindow(self.tabEntries[tab], toCell: cell)
        }
        chrome.onReorderTabs = { [weak self] order in
            guard let self else { return }
            let entries = self.tabEntries
            guard order.count == entries.count, Set(order) == Set(entries.indices) else { return }
            self.session.reorderTabEntries(order.map { entries[$0] })
        }
        chrome.canCombinePanes = { [weak self] in self?.canCombinePanes ?? false }
        chrome.onCombinePanes = { [weak self] in self?.combinePanes() }
        chrome.onUngroupShownTab = { [weak self] in
            guard let self, let group = self.session.activeGroupID else { return }
            self.session.ungroup(group, activate: true)
        }
        chrome.onUngroupTab = { [weak self] tab in
            guard let self, self.tabEntries.indices.contains(tab) else { return }
            self.session.ungroup(self.tabEntries[tab], activate: true)
        }
    }

    private func workspaceMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        let autoHide = NSMenuItem(
            title: L("タブバーを自動的に隠す"),
            action: #selector(WorkspaceController.toggleAutoHideTabs),
            keyEquivalent: ""
        )
        autoHide.target = self
        autoHide.state = autoHideTabs ? .on : .off
        menu.addItem(autoHide)
        let position = menu.addItem(withTitle: L("タブバーの位置"), action: nil, keyEquivalent: "")
        position.submenu = tabBarPositionMenu()
        let pane = menu.addItem(withTitle: L("ペイン"), action: nil, keyEquivalent: "")
        pane.submenu = activePaneMenu()
        menu.addItem(
            withTitle: L("新しいウィンドウを自動で追加するアプリ…"),
            action: canChooseAutoGroupApplications ? #selector(WorkspaceController.chooseAutoGroupApplications) : nil,
            keyEquivalent: ""
        ).target = self
        menu.addItem(.separator())
        menu.addItem(
            withTitle: L("ワークスペース名を変更…"), action: #selector(WorkspaceController.renameFromMenu), keyEquivalent: ""
        ).target = self
        menu.addItem(
            withTitle: L("ワークスペースを削除…"), action: #selector(WorkspaceController.deleteFromMenu), keyEquivalent: ""
        ).target = self
        return menu
    }

    private func wireSession() {
        session.workspaceWindowID = { [weak self] in
            guard let self, !self.quitting, self.window.windowNumber > 0 else { return nil }
            return CGWindowID(self.window.windowNumber)
        }
        session.onFocusOtherSpaceWindow = { [weak self] id in
            guard let self, !self.quitting else { return false }
            return self.spaceGroup.show(id, from: self)
        }
        session.onSpacePlacementChange = { [weak self] changed, movedElsewhere in
            guard let self, !self.quitting else { return }
            let activeDrag = self.managedWindowDrag.flatMap { drag in
                movedElsewhere.contains(drag.id) ? drag : nil
            }
            let recentDrag = self.pendingSpaceTransferRollback.flatMap { pending in
                ProcessInfo.processInfo.systemUptime < pending.deadline
                    && movedElsewhere.contains(pending.drag.id)
                    ? pending.drag : nil
            }
            let dragToRestore = activeDrag ?? recentDrag
            self.pendingSpaceTransferRollback = nil
            if let dragToRestore {
                self.restoreFollowedWindowsAfterSpaceTransfer(dragToRestore)
            } else {
                self.endLiveFollowMove(waitForPendingWrites: false)
                self.managedWindowDrag = nil
                self.settlingManagedWindowID = nil
                self.releasedManagedWindowMove = nil
            }
            self.tiledManagedWindows = self.tiledManagedWindows.filter {
                !self.session.windowsOnOtherSpaces.contains($0.key)
            }
            self.workspace.updateTabs(self.tabItems())
            self.session.updatePanesAfterSpaceChange(arrived: changed.subtracting(movedElsewhere))
            self.refreshSpaceWorkspaces(force: true)
            // A window back on the workspace's desktop has no aligned frame until it is fitted into its pane; until
            // then its zoom, move or resize would be taken for a displacement and put back.
            if !changed.isSubset(of: movedElsewhere), !self.suspended, !self.window.isMiniaturized,
               self.picker == nil {
                self.windowsChangedOutsideWorkspace()
            }
        }
        session.isClaimedElsewhere = { [weak self] candidate in self?.isRegisteredElsewhere?(candidate) ?? false }
        session.onAddedWindow = { [weak self] candidate in self?.autoGrouping?.remember(candidate) }
        wireChrome(workspace)
        autoGroupPage.register = { [weak self] urls in
            guard let self, self.restorePrompt == nil else { return false }
            return self.autoGrouping?.register(applicationsAt: urls, in: self) ?? false
        }
        autoGroupPage.remove = { [weak self] bundleID in
            guard let self else { return }
            self.autoGrouping?.unregister(bundleID, from: self)
        }
        session.onFocusStartPage = { [weak self] in
            guard let self, !self.quitting else { return }
            if !NSApp.isActive, !WindowAccess.activateFrontWindowOnly(ProcessInfo.processInfo.processIdentifier) {
                NSApp.activate(ignoringOtherApps: true)
            }
            self.window.makeKeyAndOrderFront(nil)
        }
        window.onWorkspaceFrameChange = { [weak self] in
            guard let self, !self.deferringWorkspaceSync, !self.suspended, self.picker == nil, !self.quitting
            else { return }
            self.workspace.refreshCoverage()
            self.syncManagedWindows()
        }
        workspace.onFrameInteractionBegin = { [weak self] in self?.beginWorkspaceFrameInteraction() }
        workspace.onFrameInteractionEnd = { [weak self] handsFocusBack in
            guard let self else { return }
            let frameChanged = self.workspaceFrameInteractionStartFrame.map { $0 != self.window.frame } ?? false
            self.workspaceFrameInteractionStartFrame = nil
            self.workspaceFrameInteractionActive = false
            self.extendWorkspaceFrameSettling()
            if frameChanged { self.scheduleSettledSync() }
            self.scheduleSelectedWindowRaise(activate: handsFocusBack)
        }
        session.targetFrames = { [weak self] in self?.targetFrames() ?? [:] }
        session.fitMinimumSizes = { [weak self] sizes in
            guard let self else { return false }
            let fits = self.workspace.fitPanesToMinimumSizes(sizes)
            self.window.contentView?.layoutSubtreeIfNeeded()
            return fits
        }
        workspace.onTabScroll = { [weak self] in self?.cycleTabs($0) }
        workspace.onTabHover = { [weak self] id, isHovering in
            self?.updateTabPreview(for: id, isHovering: isHovering)
        }
        workspace.stage.onGridWeightsChange = { [weak self] weights in
            self?.session.updateGridWeights(weights)
            self?.paneDividerChanged()
        }
        workspace.stage.onCustomLayoutChange = { [weak self] layout in
            guard let self else { return }
            self.session.updatePaneProportions(layout)
            self.paneDividerChanged()
            self.onSessionChange?(self)
        }
        workspace.onActivateCell = { [weak self] index in
            guard let self else { return }
            self.revealTabBarOnSelectionChange { self.session.activateCell(index) }
            // A click can land on this window's transparent aperture instead of the managed window; hand focus over explicitly.
            if self.session.cells.indices.contains(index), let id = self.session.cells[index] {
                self.session.select(id, activate: true)
            }
        }
        workspace.onTabDragBegin = { [weak self] index, token, button in
            guard let self, self.restorePrompt == nil, self.tabEntries.indices.contains(index),
                  !self.session.isPaneGroup(self.tabEntries[index])
            else { return }
            self.onTabDragBegin?(self.tabEntries[index], token, button)
        }
        workspace.onTabDragEnd = { [weak self] token, board, point, cancelled in
            self?.onTabDragEnd?(token, board, point, cancelled)
        }
        workspace.acceptsExternalTab = { [weak self] token, button in
            guard let self, self.acceptsWindowDrag else { return false }
            return self.acceptsExternalTab?(token, button) == true
        }
        workspace.onExternalTabDrop = { [weak self] token, button, index, cell in
            guard let self, self.acceptsWindowDrag else { return false }
            return self.onExternalTabDrop?(token, button, index.map(self.session.tabIndex(forEntryAt:)), cell) == true
        }
        workspace.onPaneLayoutChange = { [weak self] in
            DispatchQueue.main.async { self?.syncIfVisible() }
        }
        workspace.onToolbarMenuTracking = { [weak self] isOpen in
            guard let self else { return }
            self.isToolbarMenuOpen = isOpen
            if !isOpen { self.tabBarLastActive = ProcessInfo.processInfo.systemUptime }
        }
        workspace.onAutoHiddenToolbarMouseDown = { [weak self] event in
            self?.activateFromAutoHiddenToolbar(event)
        }
        session.onChange = { [weak self] in
            guard let self else { return }
            if let prompt = self.restorePrompt, !self.session.isStartPage(prompt.id) {
                // The tab's ×, ⌘W and bulk release dismiss the same prompt as Skip.
                self.finishRestore(prompt.id, choosing: [])
            }
            self.renderTabs()
            self.spaceGroup.tabsDidChange(in: self)
            self.onSessionChange?(self)
            self.scheduleEmptyWorkspaceDeletion()
        }
        session.onMessage = { [weak self] message in self?.showNotice(message) }
        session.onFrameCheckNeeded = { [weak self] in self?.syncIfVisible(showShortcutHint: false) }
        session.onConstraintWarningCleared = { [weak self] text in
            guard let self, self.workspace.currentNoticeText == text else { return }
            self.showNotice(.information(L("⌃ Tab / ⌃ ⇧ Tab でタブを切替")))
        }
        session.onPresentedFrames = { [weak self] frames in
            guard let self else { return }
            self.coverageGeneration += 1
            self.presentConfirmedFrames(frames, generation: self.coverageGeneration)
        }
    }

    private func presentConfirmedFrames(_ frames: [UUID: CGRect], generation: Int, attempt: Int = 0) {
        guard generation == coverageGeneration, let screen = NSScreen.screens.first else { return }
        if frames.isEmpty {
            workspace.presentFrames([:])
            return
        }
        guard !suspended, !quitting else { return }
        do {
            let rendered = try WindowAccess.windowServerWindows().filter { $0.layer == 0 }
            var covered: [Int: CGRect] = [:]
            var pending = false
            for (index, id) in session.cells.enumerated() {
                guard let id, !session.windowsOnOtherSpaces.contains(id), let frame = frames[id],
                      let managed = session.windows.first(where: { $0.id == id })
                else { continue }
                let candidates = rendered.filter {
                    $0.processID == managed.candidate.application.processIdentifier
                }.map(\.frame)
                if let confirmed = WindowGeometry.confirmedCoverage(for: frame, renderedFrames: candidates) {
                    covered[index] = WindowGeometry.screenRect(from: confirmed, primaryScreenTop: screen.frame.maxY)
                    pending = pending || confirmed != frame
                } else {
                    pending = true
                }
            }
            workspace.presentFrames(covered)
            if attempt == 0, window.isOnActiveSpace { window.orderFront(nil) }
            if pending, attempt < 6 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    self?.presentConfirmedFrames(frames, generation: generation, attempt: attempt + 1)
                }
            }
        } catch {
            workspace.presentFrames([:])
            WindowAccess.logger.error("\(error.localizedDescription, privacy: .public)")
            showNotice(.attention(error.localizedDescription))
        }
    }

    // MARK: Layout

    private func targetFrames() -> [Int: CGRect] {
        guard let primaryScreen = NSScreen.screens.first else { return [:] }
        window.contentView?.layoutSubtreeIfNeeded()
        return Dictionary(
            uniqueKeysWithValues: workspace.gridAreas.enumerated().map { index, stage in
                let rect = window.convertToScreen(stage.convert(stage.bounds, to: nil))
                return (index, WindowGeometry.accessibilityRect(from: rect, primaryScreenTop: primaryScreen.frame.maxY))
            }
        )
    }

    private func renderTabs() {
        if workspace.hoveredAppChoiceID == nil { cancelTabPreview() }
        refreshWindowObservers()
        updateSpacePlacementTimer()
        workspace.closesWindowsOnRelease = session.closesWindowsOnRelease
        if let layout = session.customLayout {
            workspace.setCustomLayout(layout, activeCell: session.activeCell)
        } else {
            workspace.setGrid(session.gridSize, activeCell: session.activeCell, weights: session.gridWeights)
        }
        workspace.setPaneIndicators(switchTargetCell: session.tabSwitchCell, pinnedCells: session.pinnedCells)
        let tabs = workspace.setTabs(tabItems())
        for (index, tab) in tabs.enumerated() {
            tab.select.target = self
            tab.select.action = #selector(selectTab(_:))
            tab.select.tag = index
            tab.close.target = self
            tab.close.action = #selector(removeTab(_:))
            tab.close.tag = index
        }
        workspace.showManagedWindows(!tabIDs.isEmpty)
        workspace.setCombineButton(
            ungroups: session.activeGroupID != nil, enabled: session.activeGroupID != nil || canCombinePanes
        )
        updateStartPages()
        let selectedEntry = session.selectedTabEntry
        if let selected = tabs.first(where: { $0.id == selectedEntry }) { workspace.revealTab(selected.view) }
        window.invalidateShadow()
        refreshSpaceWorkspaces()
    }

    private func updateTabPreview(for id: UUID, isHovering: Bool) {
        if !isHovering {
            guard tabHoverSwitchPolicy.mouseExited(id) else { return }
            cancelTabPreview()
            return
        }
        cancelTabImagePreview()
        tabHoverSwitchTask?.cancel()
        tabHoverSwitchTask = nil
        workspace.hideTabPreview()
        tabHoverSwitchPolicy.mouseEntered(id)
        if switchesTabsOnHover {
            scheduleTabHoverSwitch(for: id)
        }
        guard showsTabHoverPreview else { return }
        scheduleTabPreview(for: id)
    }

    private func scheduleTabHoverSwitch(for id: UUID) {
        guard workspace.hoveredAppChoiceID != id else { return }
        let delay = UInt64(tabHoverSwitchDelay * 1_000_000_000)
        tabHoverSwitchTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delay)
            } catch {
                return
            }
            guard let self,
                  self.tabHoverSwitchPolicy.shouldSwitch(
                      id: id, enabled: self.switchesTabsOnHover, selectedID: self.session.selectedID,
                      availableTabIDs: self.session.tabEntries
                  )
            else { return }
            self.selectTab(at: self.session.tabEntries.firstIndex(of: id) ?? -1)
        }
    }

    private func scheduleTabPreview(for id: UUID) {
        let candidate = session.managedByID[id]?.candidate
            ?? session.groupMembers(id).compactMap { session.managedByID[$0]?.candidate }.first
        guard let candidate, let windowID = session.access.windowID(candidate.element) else { return }
        let delay = UInt64(tabHoverPreviewDelay * 1_000_000_000)
        // WindowThumbnails keeps the window list and images it saw first; each hover needs the window as it is now.
        let thumbnails = WindowThumbnails()
        tabPreviewTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.tabHoverSwitchPolicy.hoveredTabID == id else { return }
            guard self.workspace.isPointerOverTab(id) else {
                self.updateTabPreview(for: id, isHovering: false)
                return
            }
            let image = await thumbnails.image(for: windowID)
            guard !Task.isCancelled, self.tabHoverSwitchPolicy.hoveredTabID == id else { return }
            guard self.workspace.isPointerOverTab(id) else {
                self.updateTabPreview(for: id, isHovering: false)
                return
            }
            guard let image else { return }
            self.workspace.showTabPreview(image)
            self.tabPreviewMonitorTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(nanoseconds: 100_000_000)
                    } catch {
                        return
                    }
                    guard let self, self.tabHoverSwitchPolicy.hoveredTabID == id else { return }
                    guard self.workspace.isPointerOverTab(id) else {
                        self.updateTabPreview(for: id, isHovering: false)
                        return
                    }
                }
            }
        }
    }

    private func cancelTabImagePreview() {
        tabPreviewTask?.cancel()
        tabPreviewTask = nil
        tabPreviewMonitorTask?.cancel()
        tabPreviewMonitorTask = nil
        workspace.hideTabPreview()
    }

    private func cancelTabPreview() {
        cancelTabImagePreview()
        tabHoverSwitchTask?.cancel()
        tabHoverSwitchTask = nil
    }

    func setSwitchesTabsOnHover(_ enabled: Bool) {
        guard switchesTabsOnHover != enabled else { return }
        switchesTabsOnHover = enabled
        if !enabled {
            tabHoverSwitchTask?.cancel()
            tabHoverSwitchTask = nil
        }
    }

    func setSwitchesTabsOnScroll(_ enabled: Bool) {
        workspace.setSwitchesTabsOnScroll(enabled)
    }

    func setNewTabInsertionPosition(_ position: NewTabInsertionPosition) {
        session.newTabInsertionPosition = position
    }

    func setTabHoverSwitchDelay(_ delay: TimeInterval) {
        guard delay.isFinite, TabHoverSwitchDelaySettings.delayRange.contains(delay) else {
            WindowAccess.logger.error("Invalid tab hover switch delay: \(delay, privacy: .public)")
            return
        }
        tabHoverSwitchDelay = delay
        if switchesTabsOnHover, let hoveredTabID = tabHoverSwitchPolicy.hoveredTabID {
            tabHoverSwitchTask?.cancel()
            scheduleTabHoverSwitch(for: hoveredTabID)
        }
    }

    func setShowsTabHoverPreview(_ enabled: Bool) {
        guard showsTabHoverPreview != enabled else { return }
        showsTabHoverPreview = enabled
        if enabled, let hoveredTabID = tabHoverSwitchPolicy.hoveredTabID {
            scheduleTabPreview(for: hoveredTabID)
        } else {
            cancelTabImagePreview()
        }
    }

    func setTabHoverPreviewDelay(_ delay: TimeInterval) {
        guard delay.isFinite, TabPreviewSettings.delayRange.contains(delay) else {
            WindowAccess.logger.error("Invalid tab preview delay: \(delay, privacy: .public)")
            return
        }
        tabHoverPreviewDelay = delay
        if showsTabHoverPreview, let hoveredTabID = tabHoverSwitchPolicy.hoveredTabID {
            cancelTabImagePreview()
            scheduleTabPreview(for: hoveredTabID)
        }
    }

    private func tabItems() -> [WorkspaceTabItem] {
        let shortcutNumbers = Dictionary(
            uniqueKeysWithValues: session.numberedTabTargets.enumerated().compactMap { index, id in
                KeyboardShortcutAction.shortcutNumber(at: index).map { (id, $0) }
            }
        )
        return tabEntries.map { id in
            var item = session.isPaneGroup(id) ? paneGroupTabItem(id) : tabItem(id)
            item.shortcutNumber = showsNumberedTabHints ? shortcutNumbers[id] : nil
            item.hasManagedWindow = session.managedWindowID(forTabEntry: id) != nil
            item.hasCustomName = session.customTabName(for: id) != nil
            item.tabPinned = session.isTabPinned(id)
            item.lastUse = session.lastUse(ofTabEntry: id)
            return item
        }
    }

    /// `choosingOverviewSelection` switches to the thumbnail picked with the arrow keys as the hints go away, for when
    /// Control+Shift is released.
    func setNumberedTabHintsVisible(_ visible: Bool, choosingOverviewSelection: Bool = false) {
        guard showsNumberedTabHints != visible, !quitting else { return }
        let chosen = !visible && choosingOverviewSelection && tabOverview.isVisible ? tabOverview.selectedIndex : nil
        showsNumberedTabHints = visible
        workspace.updateTabs(tabItems())
        if visible, autoHideTabs { updateAutoHiddenTabBar(at: NSEvent.mouseLocation) }
        if visible {
            scheduleTabOverview()
        } else {
            tabOverviewDismissed = false
            hideTabOverview()
            if let chosen { selectTab(at: chosen) }
        }
    }

    /// Holding Control+Shift alone for a moment spreads thumbnails of the numbered tabs over the panes.
    private func scheduleTabOverview() {
        tabOverviewTimer?.invalidate()
        tabOverviewTimer = nil
        guard showsTabOverview else { return }
        let timer = Timer(timeInterval: max(0, tabOverviewDelay), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tabOverviewTimer = nil
                self?.showTabOverview()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        tabOverviewTimer = timer
    }

    func showTabOverview() {
        // Showing it now supersedes a scheduled show, which would clear a thumbnail picked with the arrow keys.
        tabOverviewTimer?.invalidate()
        tabOverviewTimer = nil
        guard showsTabOverview, showsNumberedTabHints, !tabOverviewDismissed, !quitting, window.isVisible,
              !window.isMiniaturized,
              window.attachedSheet == nil
        else { return }
        let targets = session.numberedTabTargets
        window.contentView?.layoutSubtreeIfNeeded()
        let area = workspace.gridAreas.map { window.convertToScreen($0.convert($0.bounds, to: nil)) }
            .reduce(NSRect.null) { $0.union($1) }
        guard !targets.isEmpty, !area.isNull, area.width > 0, area.height > 0 else { return }
        let items = targets.enumerated().map { index, id in
            let tab = session.isPaneGroup(id) ? paneGroupTabItem(id) : tabItem(id)
            let windowID = session.managedWindowID(forTabEntry: id)
                .flatMap { session.managedByID[$0] }
                .flatMap { session.windowNumber(of: $0) }
            return TabOverviewItem(
                number: KeyboardShortcutAction.shortcutNumber(at: index), title: tab.title, icon: tab.icon,
                windowID: windowID, onOtherSpace: tab.onOtherSpace
            )
        }
        let start = session.selectedTabEntry.flatMap { session.tabEntries.firstIndex(of: $0) } ?? 0
        tabOverview.show(
            items, over: area, start: start, thumbnails: WindowThumbnails(maxSize: CGSize(width: 1280, height: 800)),
            onSelect: { [weak self] index in
                guard let self else { return }
                self.dismissTabOverview()
                self.selectTab(at: index)
            },
            onCancel: { [weak self] in self?.dismissTabOverview() }
        )
    }

    /// Closes the overview, or keeps it from opening, until Control+Shift is released.
    func dismissTabOverview() {
        guard showsNumberedTabHints else { return }
        tabOverviewDismissed = true
        hideTabOverview()
    }

    private func hideTabOverview() {
        tabOverviewTimer?.invalidate()
        tabOverviewTimer = nil
        if tabOverview.isVisible { tabOverview.hide() }
    }

    private func tabTitle(_ id: UUID) -> String {
        if let name = session.customTabName(for: id) { return name }
        if session.isPaneGroup(id) { return CombinedTabTitle.joined(session.groupMembers(id).map(tabTitle)) }
        guard let candidate = session.managedByID[id]?.candidate else { return L("新しいタブ") }
        return candidate.title.isEmpty ? candidate.application.localizedName ?? "App" : candidate.title
    }

    private func renameTab(_ id: UUID) {
        guard !quitting, window.attachedSheet == nil, session.managedWindowID(forTabEntry: id) != nil else { return }
        let alert = NSAlert()
        alert.messageText = L("タブ名を変更")
        alert.informativeText = L("空欄で保存するとウィンドウ名に戻ります。")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = tabTitle(id)
        field.setAccessibilityLabel(alert.messageText)
        alert.accessoryView = field
        alert.addButton(withTitle: L("保存"))
        alert.addButton(withTitle: L("キャンセル"))
        alert.window.initialFirstResponder = field
        bringToFront()
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.session.setCustomTabName(field.stringValue, for: id)
        }
    }

    private func paneGroupTabItem(_ group: UUID) -> WorkspaceTabItem {
        let members = session.groupMembers(group)
        let names = members.map(tabTitle)
        let customName = session.customTabName(for: group)
        let title = customName ?? CombinedTabTitle.joined(names)
        let labels = members.map {
            (session.managedByID[$0]?.tabLabel ?? L("新しいタブ"))
                + (session.windowsOnOtherSpaces.contains($0) ? " · " + L("別のデスクトップにあります") : "")
        }
        let playingAudio = members.contains { id in
            session.managedByID[id].map { isPlayingAudio($0.candidate) } ?? false
        }
        let active = session.activeGroupID == group
        let applications = Set(members.compactMap { session.managedByID[$0]?.candidate.applicationID })
        return WorkspaceTabItem(
            id: group,
            title: title,
            toolTip: (customName.map { $0 + " · " } ?? "") + L("まとめたタブ") + " · " + labels.joined(separator: " | ")
                + (session.isTabPinned(group) ? " · " + L("タブ固定中") : "")
                + (playingAudio ? " · " + L("音声を再生中") : ""),
            icon: nil,
            selected: active,
            displayed: active,
            tabPinned: session.isTabPinned(group),
            // Windows of one application color the combined tab like their own tabs.
            applicationID: applications.count == 1 ? applications.first : nil,
            playingAudio: playingAudio,
            onOtherSpace: members.contains(where: session.windowsOnOtherSpaces.contains),
            paneGroup: true,
            combinedWindows: members.indices
                .map { (names[$0], session.managedByID[members[$0]]?.candidate.application.icon) },
            combinedMembers: members.map(combinedMemberItem)
        )
    }

    private func combinedMemberItem(_ id: UUID) -> WorkspaceTabItem {
        let candidate = session.managedByID[id]?.candidate
        let title = tabTitle(id)
        let playingAudio = candidate.map(isPlayingAudio) ?? false
        let onOtherSpace = session.windowsOnOtherSpaces.contains(id)
        return WorkspaceTabItem(
            id: id,
            title: title,
            toolTip: (session.managedByID[id]?.tabLabel ?? title) + " · " + L("まとめたタブにあります")
                + (playingAudio ? " · " + L("音声を再生中") : "")
                + (onOtherSpace ? " · " + L("別のデスクトップにあります") : ""),
            icon: candidate?.application.icon,
            selected: false,
            hasManagedWindow: candidate != nil,
            applicationID: candidate?.applicationID,
            playingAudio: playingAudio,
            onOtherSpace: onOtherSpace,
            lastUse: session.lastUse(ofTabEntry: id),
            inCombinedTab: true
        )
    }

    private func tabItem(_ id: UUID) -> WorkspaceTabItem {
        let selected = id == session.selectedID
        let cell = session.cellIndex(for: id)
        let displayed = session.isSplit && cell != nil
        let side =
            session.isSplit
                ? cell.map {
                    session.customLayout == nil
                        ? L("%d行%d列 · ", $0 / session.gridSize.columns + 1, $0 % session.gridSize.columns + 1)
                        : L("ペイン %d", $0 + 1) + " · "
                } ?? "" : ""
        let candidate = session.managedByID[id]?.candidate
        let title = tabTitle(id)
        let pinned = cell.map { session.isPanePinned($0) } ?? false
        let tabPinned = session.isTabPinned(id)
        let playingAudio = candidate.map(isPlayingAudio) ?? false
        let onOtherSpace = session.windowsOnOtherSpaces.contains(id)
        return WorkspaceTabItem(
            id: id,
            title: side + title,
            toolTip: side + (session.managedByID[id]?.tabLabel ?? title) + (pinned ? " · " + L("固定中") : "")
                + (tabPinned ? " · " + L("タブ固定中") : "")
                + (playingAudio ? " · " + L("音声を再生中") : "")
                + (onOtherSpace ? " · " + L("別のデスクトップにあります") : ""),
            icon: candidate?.application.icon,
            selected: selected,
            displayed: displayed,
            pinned: pinned,
            tabPinned: tabPinned,
            tabSwitchTarget: session.activeGroupID == nil && cell != nil && cell == session.tabSwitchCell,
            applicationID: candidate?.applicationID,
            titleLeadingText: side,
            playingAudio: playingAudio,
            onOtherSpace: onOtherSpace
        )
    }

    /// Reconfigures the tabs in place: `renderTabs` would end a tab drag and scroll to the selected tab.
    @objc private func audioPlaybackChanged() {
        guard !quitting, showsAudioIndicators else { return }
        workspace.updateTabs(tabItems())
    }

    private var spacePlacementTimer: Timer?

    private func updateSpacePlacementTimer() {
        guard !quitting, !session.windows.isEmpty else {
            spacePlacementTimer?.invalidate()
            spacePlacementTimer = nil
            return
        }
        guard spacePlacementTimer == nil else { return }
        // Moving a window in Mission Control need not change the active Space or send an AX frame notification.
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, !self.quitting else { return timer.invalidate() }
                self.refreshWindowSpaces()
            }
        }
        spacePlacementTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc func refreshWindowSpaces() {
        guard !quitting else { return }
        session.refreshSpacePlacement(force: true)
        refreshSpaceWorkspaces(force: true)
    }

    /// Checks which desktops the windows are on for the workspaces sharing these tabs on other desktops.
    private func refreshSpaceWorkspaces(force: Bool = false) {
        guard !quitting else { return }
        if isSpaceMember { return spaceGroup.primary?.refreshSpaceWorkspaces(force: force) ?? () }
        guard !session.windows.isEmpty else {
            spaceGroup.closeMembers()
            // Without windows on any desktop, the workspace comes back when asked for, like a new one.
            window.holdsOrderedOut = false
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - spaceGroupLastRefresh >= 0.1 else { return }
        spaceGroupLastRefresh = now
        spaceGroup.refresh()
    }

    /// Keeps the workspace off screen while none of its windows are on its desktop, or shows it over them again.
    func holdOffDesktop(_ hold: Bool) {
        guard hold != window.holdsOrderedOut else { return }
        if hold {
            guard window.isVisible else { return }
            workspace.hideAutoHiddenToolbar()
            window.holdsOrderedOut = true
        } else {
            window.holdsOrderedOut = false
            window.orderFrontRegardless()
        }
    }

    /// Makes this workspace stand in for `group`'s primary workspace on another desktop.
    func join(_ group: SpaceWorkspaceGroup) {
        spaceGroup = group
    }

    @objc private func activeSpaceDidChange() {
        refreshWindowSpaces()
        spaceChangeRefreshes.forEach { $0.cancel() }
        spaceChangeRefreshes = [0.15, 0.35].map { delay in
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.refreshWindowSpaces() }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return work
        }
    }


    private func updateStartPages() {
        let visible = Set(session.cells.compactMap { $0 }.filter(session.isStartPage))
        for (id, page) in startPages where !visible.contains(id) {
            page.removeFromSuperview()
            startPages.removeValue(forKey: id)
        }
        for id in visible {
            guard let cell = session.cellIndex(for: id) else { continue }
            let area = workspace.gridAreas[cell]
            let prompt = restorePrompt.flatMap { $0.id == id ? $0 : nil }
            let page = startPages[id] ?? NSHostingView(rootView: NewTabPage(
                restoration: prompt.map {
                    NewTabPage.Restoration(workspace: $0.workspace, skip: { [weak self] in
                        self?.finishRestore(id, choosing: [])
                    })
                },
                access: session.access,
                isAvailable: { [weak self] candidate in
                    guard let self, !self.quitting else { return false }
                    return !self.session.contains(candidate) && !self.session.isClaimedElsewhere(candidate)
                        && !(prompt?.excluding.contains { $0.isSameWindow(as: candidate) } ?? false)
                },
                launch: { [weak self] url in
                    guard let self, !self.quitting else { throw CancellationError() }
                    return try await self.launchWindows(at: url, from: id)
                },
                choose: { [weak self] candidates in
                    guard let self, !self.quitting, self.session.cellIndex(for: id) != nil else { return false }
                    if prompt != nil { return self.finishRestore(id, choosing: candidates) }
                    return self.session.fillStartPage(id, with: candidates)
                },
                searchItems: { [weak self] in self?.tabSearchItems() ?? [] },
                chooseDockMenuItem: { [weak self] path, items, url in
                    guard let self, !self.quitting else { throw CancellationError() }
                    let windows = try await self.session.chooseDockMenuItem(path, in: items, of: url, from: id)
                    if let appID = windows.first?.application.bundleIdentifier { RecentApplications().record(appID) }
                    return windows
                },
                autoGroup: autoGroupPage
            ))
            if page.superview !== area {
                // The pane owns the viewport size, not the scroll view's ideal content size.
                page.sizingOptions = []
                page.translatesAutoresizingMaskIntoConstraints = false
                area.addSubview(page)
                NSLayoutConstraint.activate([
                    page.leadingAnchor.constraint(equalTo: area.leadingAnchor),
                    page.trailingAnchor.constraint(equalTo: area.trailingAnchor),
                    page.topAnchor.constraint(equalTo: area.topAnchor),
                    page.bottomAnchor.constraint(equalTo: area.bottomAnchor),
                ])
                startPages[id] = page
            }
        }
    }

    private func refreshWindowObservers() {
        let applications = Dictionary(
            session.windows.map { ($0.candidate.application.processIdentifier, $0.candidate.application) },
            uniquingKeysWith: { first, _ in first }
        )
        windowObservers = windowObservers.filter { applications[$0.key] != nil }
        for (pid, application) in applications {
            if windowObservers[pid] == nil {
                windowObservers[pid] = WindowEventObserver(
                    application: application,
                    onFocusChange: { [weak self] in
                        Task { @MainActor in self?.focusedWindowChanged(for: pid) }
                    },
                    onWindowChange: { [weak self] element in
                        MainActor.assumeIsolated {
                            guard let self, self.session.windows.contains(where: {
                                CFEqual($0.candidate.element, element)
                            }) else { return }
                            self.windowsChangedOutsideWorkspace(element)
                        }
                    },
                    onWindowRestore: { [weak self] element in
                        MainActor.assumeIsolated {
                            guard let self, self.session.windows.contains(where: {
                                CFEqual($0.candidate.element, element)
                            }) else { return }
                            self.windowRestoredOutsideWorkspace(element)
                        }
                    }
                )
            }
            windowObservers[pid]?.observeMinimizing(
                of: session.windows.filter { $0.candidate.application.processIdentifier == pid }
                    .map(\.candidate.element)
            )
        }
    }

    private var displacedWindowTimer: Timer?

    private var isSettlingWorkspaceFrame: Bool {
        workspaceFrameInteractionActive || window.inLiveResize
            || ProcessInfo.processInfo.systemUptime < workspaceFrameSettleDeadline
    }

    private func extendWorkspaceFrameSettling() {
        workspaceFrameSettleDeadline = ProcessInfo.processInfo.systemUptime + Self.workspaceFrameSettleInterval
    }

    private func paneDividerChanged() {
        // Both sides can still report intermediate frames after the first refit.
        extendWorkspaceFrameSettling()
        // Dragging the divider itself supersedes any window drag that was still settling.
        guard managedWindowDrag == nil else { return }
        settlingManagedWindowID = nil
        releasedManagedWindowMove = nil
    }

    /// The user moves, resizes or maximizes the workspace, and its windows follow it rather than the other way round.
    private func beginWorkspaceFrameInteraction() {
        pendingSpaceTransferRollback = nil
        workspaceFrameInteractionStartFrame = window.frame
        workspaceFrameInteractionActive = true
        // A window left out of syncing, e.g. one whose late frame was taken for a resize, follows the workspace again.
        guard let id = managedWindowDrag?.id ?? settlingManagedWindowID else { return }
        endLiveFollowMove(waitForPendingWrites: false)
        managedWindowDrag = nil
        settlingManagedWindowID = nil
        session.expectPaneFrame(for: id)
    }

    /// WindowDock's own changes also send notifications; refitting an aligned window is a no-op.
    func windowsChangedOutsideWorkspace(
        _ element: AXUIElement? = nil, mouseButtonDown: Bool = NSEvent.pressedMouseButtons & 1 != 0
    ) {
        session.refreshSpacePlacement()
        if let element, session.windows.contains(where: {
            CFEqual($0.candidate.element, element) && session.windowsOnOtherSpaces.contains($0.id)
        }) { return }
        if let element, followMinimizing(of: element) { return }
        guard returnsDisplacedWindows, !suspended, !quitting else { return }
        if managedWindowMoveAction == .follow, let element {
            if let drag = managedWindowDrag, CFEqual(drag.element, element) {
                do {
                    updateManagedWindowDrag(with: try session.access.frame(element), mouseButtonDown: mouseButtonDown)
                } catch {
                    managedWindowDragSamplingFailed(error)
                }
                return
            }
            // The timer below still runs, so the drag is finished even if the release is missed.
            if mouseButtonDown, !isSettlingWorkspaceFrame { beginManagedWindowResize(of: element) }
        }
        displacedWindowTimer?.invalidate()
        // Wait for the change, such as a zoom animation, to finish.
        let timer = Timer(timeInterval: 0.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.returnDisplacedWindows() }
        }
        displacedWindowTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func returnDisplacedWindows() {
        displacedWindowTimer = nil
        session.refreshSpacePlacement(force: true)
        guard returnsDisplacedWindows, !suspended, !quitting, !window.isMiniaturized, picker == nil,
              window.attachedSheet == nil,
              fullScreenExitTimer?.isValid != true
        else {
            settlingManagedWindowID = nil
            return
        }
        // Windows dragged with the mouse are put back once the button is released.
        guard NSEvent.pressedMouseButtons == 0 else { return windowsChangedOutsideWorkspace() }
        // The release may not have been seen yet; finishing schedules this check again.
        guard managedWindowDrag == nil else { return finishManagedWindowDrag() }
        let settlingPaneID = session.isSplit ? settlingManagedWindowID : nil
        if let id = settlingManagedWindowID {
            settlingManagedWindowID = nil
            // Compare the resized window with its new pane, so it is fitted or its late zoom is followed.
            session.expectPaneFrame(for: id)
        }
        if returnsFullScreenWindows, session.leaveFullScreen() {
            refitAfterLeavingFullScreen(raiseWindows: false)
        } else if !followDisplacedWindow(settlingPaneID: settlingPaneID) {
            session.refitDisplacedWindows()
        }
    }

    /// In follow mode, restoring any window of a minimized workspace restores the workspace with all its windows.
    func windowRestoredOutsideWorkspace(_ element: AXUIElement) {
        session.refreshSpacePlacement(force: true)
        if session.windows.contains(where: {
            CFEqual($0.candidate.element, element) && session.windowsOnOtherSpaces.contains($0.id)
        }) { return }
        if managedWindowMoveAction == .follow, !quitting, window.isMiniaturized,
           session.windows.contains(where: { CFEqual($0.candidate.element, element) }) {
            window.deminiaturize(nil)
            return
        }
        windowsChangedOutsideWorkspace(element)
    }

    /// In follow mode, minimizing a shown window minimizes its workspace along with the other windows.
    /// Returns true when the workspace followed.
    private func followMinimizing(of element: AXUIElement) -> Bool {
        guard managedWindowMoveAction == .follow, !quitting, !suspended, !window.isMiniaturized, window.isVisible,
              picker == nil, window.attachedSheet == nil,
              let managed = session.windows.first(where: { CFEqual($0.candidate.element, element) }),
              !session.windowsOnOtherSpaces.contains(managed.id),
              session.cells.contains(managed.id),
              (try? session.access.isMinimized(element)) == true
        else { return false }
        displacedWindowTimer?.invalidate()
        displacedWindowTimer = nil
        settlingManagedWindowID = nil
        window.miniaturize(nil)
        return true
    }

    /// Applies a settled move, resize or zoom of a shown window to the workspace, e.g. one that finished after the
    /// mouse was released or one the press did not reach. Returns false when nothing followed.
    private func followDisplacedWindow(settlingPaneID: UUID?) -> Bool {
        guard managedWindowMoveAction == .follow else { return false }
        // Frames that differ right after the workspace's own change are its windows catching up; they are refitted.
        let settling = isSettlingWorkspaceFrame
        if let released = releasedManagedWindowMove {
            releasedManagedWindowMove = nil
            if !settling, ProcessInfo.processInfo.systemUptime < released.deadline {
                if followTile(of: released.id, untiled: released.untiled) { return true }
                // macOS can still be animating the window into its tile, e.g. while its app is too busy to report the
                // steps; look again once its frame stops changing.
                if let managed = session.managedByID[released.id],
                   let frame = try? session.access.frame(managed.candidate.element),
                   !WindowGeometry.fits(frame, requested: released.frame, tolerance: 1)
                {
                    releasedManagedWindowMove = (released.id, released.untiled, released.deadline, frame)
                    settlingManagedWindowID = released.id
                    windowsChangedOutsideWorkspace()
                    return true
                }
            }
        }
        for id in session.cells.compactMap({ $0 }) {
            if tiledManagedWindows[id] != nil, !workspace.snapsToScreenEdges { continue }
            guard !session.windowsOnOtherSpaces.contains(id), let managed = session.managedByID[id],
                  !session.access.isFullScreen(managed.candidate.element),
                  let minimized = try? session.access.isMinimized(managed.candidate.element)
            else { continue }
            if minimized, followMinimizing(of: managed.candidate.element) { return true }
            // While its neighbours catch up, only the dragged window can finish changing the layout.
            let followsFrame = settlingPaneID.map { $0 == id } ?? !settling
            guard !minimized, followsFrame,
                  let aligned = session.alignedFrame(for: id),
                  let frame = try? session.access.frame(managed.candidate.element),
                  !WindowGeometry.fits(frame, requested: aligned, tolerance: 1),
                  let geometry = paneGeometry(for: id)
            else { continue }
            // A user can drag back near an earlier split. Only discard a precise match for the dragged window.
            let late = session.isLateFrameRequest(frame, for: id, allowingSizeRounding: id != settlingPaneID)
            let interaction = classifyManagedWindowInteraction(
                start: aligned, current: frame, pane: geometry.pane, workspaceContent: geometry.workspaceContent,
                isLateFrameRequest: late
            )
            if applyManagedWindowInteraction(
                interaction, id: id, workspaceFrame: window.frame, pane: geometry.pane,
                workspaceContent: geometry.workspaceContent
            ) { return true }
        }
        return false
    }

    /// Follows macOS tiling a shown window after it was released, e.g. into half the screen when it was dropped on a
    /// screen edge: the workspace takes the tile, or gets back its size from before an earlier tile once the window gets
    /// back its own. Returns false when the window was neither tiled nor given back its size.
    private func followTile(of id: UUID, untiled: UntiledShape) -> Bool {
        guard !session.windowsOnOtherSpaces.contains(id), session.cells.contains(id),
              let managed = session.managedByID[id],
              let aligned = session.alignedFrame(for: id),
              let frame = try? session.access.frame(managed.candidate.element),
              !WindowGeometry.fits(frame, requested: aligned, tolerance: 1),
              let primaryScreen = NSScreen.screens.first
        else { return false }
        if Self.hasSize(frame.size, untiled.windowSize) {
            guard tiledManagedWindows.removeValue(forKey: id) != nil,
                  let restored = untiledWorkspaceFrame(untiled, at: frame)
            else { return false }
            setFollowedWorkspaceFrame(restored)
            return true
        }
        let tile = WindowGeometry.screenRect(from: frame, primaryScreenTop: primaryScreen.frame.maxY)
        for visibleFrame in NSScreen.screens.map(\.visibleFrame) {
            guard let target = WorkspaceSnap.frame(
                forWindowTile: tile, visibleFrame: visibleFrame, minimumSize: window.minSize
            ) else { continue }
            tiledManagedWindows[id] = untiled
            // Keep the pre-tile shape so moving the window away later still restores the workspace.
            guard workspace.snapsToScreenEdges else { return true }
            if WindowGeometry.fits(target, requested: visibleFrame, tolerance: 1) {
                // Filling the screen maximizes the workspace, as zooming the window does.
                return applyManagedWindowInteraction(
                    .maximize, id: id, workspaceFrame: window.frame, pane: aligned, workspaceContent: aligned
                )
            }
            setFollowedWorkspaceFrame(target)
            return true
        }
        return false
    }

    private func setFollowedWorkspaceFrame(_ frame: NSRect) {
        window.setWorkspaceFrame(frame)
        settledSyncGeneration += 1
        session.realign(raiseWindows: false)
    }

    private func untiledShape(of drag: ManagedWindowDrag) -> UntiledShape {
        let workspace = WindowGeometry.accessibilityRect(
            from: drag.workspaceFrame, primaryScreenTop: NSScreen.screens.first?.frame.maxY ?? 0
        )
        return UntiledShape(
            windowSize: drag.startFrame.size, workspaceSize: drag.workspaceFrame.size,
            paneOffset: CGVector(dx: drag.pane.minX - workspace.minX, dy: drag.pane.minY - workspace.minY)
        )
    }

    /// The workspace frame from before its window's tile, placed so that the window's pane lies at `windowFrame`.
    private func untiledWorkspaceFrame(_ untiled: UntiledShape, at windowFrame: CGRect) -> NSRect? {
        guard let primaryScreen = NSScreen.screens.first else { return nil }
        return WindowGeometry.screenRect(
            from: CGRect(
                x: windowFrame.minX - untiled.paneOffset.dx, y: windowFrame.minY - untiled.paneOffset.dy,
                width: untiled.workspaceSize.width, height: untiled.workspaceSize.height
            ),
            primaryScreenTop: primaryScreen.frame.maxY
        )
    }

    private static func hasSize(_ size: CGSize, _ expected: CGSize) -> Bool {
        abs(size.width - expected.width) <= frameRounding.width
            && abs(size.height - expected.height) <= frameRounding.height
    }

    /// `pressLocation` is where the press reached the window, in Accessibility coordinates.
    @discardableResult
    func beginManagedWindowDrag(windowServerWindow: WindowServerWindow, pressLocation: CGPoint? = nil) -> Bool {
        session.refreshSpacePlacement(force: true)
        pendingSpaceTransferRollback = nil
        guard managedWindowMoveAction == .follow, managedWindowDrag == nil,
              let window = session.windows.first(where: {
                  session.windowNumber(of: $0) == windowServerWindow.id
              }),
              session.responsiveness.isAnswering(window.candidate),
              !session.windowsOnOtherSpaces.contains(window.id),
              let aligned = session.alignedFrame(for: window.id),
              let geometry = paneGeometry(for: window.id)
        else { return false }
        do {
            let frame = try session.access.frame(window.candidate.element)
            guard WindowGeometry.fits(frame, requested: aligned, tolerance: 1) else { return false }
            guard window.candidate.application.processIdentifier == windowServerWindow.processID,
                  WindowGeometry.fits(frame, requested: windowServerWindow.frame, tolerance: 3)
            else { return false }
            // The user now handles the window itself, so its changes are followed even right after the workspace's.
            workspaceFrameSettleDeadline = 0
            // macOS gives back no other size than the window has.
            if let untiled = tiledManagedWindows[window.id], Self.hasSize(frame.size, untiled.windowSize) {
                tiledManagedWindows[window.id] = nil
            }
            let followerFrames = captureFollowerFrames(excluding: window.id)
            startManagedWindowDrag(ManagedWindowDrag(
                id: window.id, element: window.candidate.element, windowID: windowServerWindow.id,
                processID: windowServerWindow.processID, startFrame: frame,
                startWindowServerFrame: windowServerWindow.frame, workspaceFrame: self.window.frame,
                followerFrames: followerFrames,
                pane: geometry.pane, workspaceContent: geometry.workspaceContent,
                pressedInside: pressLocation.map {
                    windowServerWindow.frame.insetBy(dx: Self.windowResizeMargin, dy: Self.windowResizeMargin)
                        .contains($0)
                } ?? false
            ))
            return true
        } catch {
            WindowAccess.logger
                .error("Could not begin following managed window: \(error.localizedDescription, privacy: .public)")
            showNotice(.attention(error.localizedDescription))
            return false
        }
    }

    private func captureFollowerFrames(excluding leaderID: UUID) -> [UUID: CGRect] {
        var frames: [UUID: CGRect] = [:]
        for follower in session.windows
            where follower.id != leaderID && !session.windowsOnOtherSpaces.contains(follower.id) {
            // The frame is read first: unlike the full-screen state, a failure tells that the app doesn't answer.
            let frame = session.responsiveness.ask(follower.candidate) { () -> CGRect? in
                do {
                    return try session.access.frame(follower.candidate.element)
                } catch {
                    WindowAccess.logger.error(
                        "Could not save a follower's frame before a managed-window drag: \(error.localizedDescription, privacy: .public)"
                    )
                    return nil
                }
            }
            guard let frame, !session.access.isFullScreen(follower.candidate.element) else { continue }
            frames[follower.id] = frame
        }
        return frames
    }

    private func startManagedWindowDrag(_ drag: ManagedWindowDrag) {
        endLiveFollowMove(waitForPendingWrites: false)
        if let id = settlingManagedWindowID {
            settlingManagedWindowID = nil
            session.expectPaneFrame(for: id)
        }
        settledSyncGeneration += 1
        let frameRate = window.screen?.maximumFramesPerSecond ?? NSScreen.main?.maximumFramesPerSecond ?? 60
        managedWindowFollowThrottle = ManagedWindowFollowThrottle(framesPerSecond: frameRate)
        managedWindowFollowFlushScheduled = false
        lastManagedWindowFollowFrame = nil
        reportedManagedWindowDragSamplingFailure = false
        reportedLiveFollowWriteFailure = false
        releasedManagedWindowMove = nil
        managedWindowDrag = drag
    }

    /// Follows a shown window that is being resized although the press did not start a drag for it, e.g. because its
    /// resize area sticks out over the window behind it.
    private func beginManagedWindowResize(of element: AXUIElement) {
        guard let managed = session.windows.first(where: { CFEqual($0.candidate.element, element) }),
              !session.windowsOnOtherSpaces.contains(managed.id),
              session.cells.contains(managed.id),
              !session.access.isFullScreen(element),
              let windowID = session.windowNumber(of: managed),
              let aligned = session.alignedFrame(for: managed.id),
              let geometry = paneGeometry(for: managed.id),
              let frame = try? session.access.frame(element),
              !session.isLateFrameRequest(frame, for: managed.id)
        else { return }
        switch classifyManagedWindowInteraction(
            start: aligned, current: frame, pane: geometry.pane, workspaceContent: geometry.workspaceContent
        ) {
        case .resizeWorkspace, .moveDivider:
            break
        default:
            return
        }
        if let drag = managedWindowDrag {
            // Take over only from a press that has not changed anything yet.
            guard drag.liveInteraction == nil, window.frame == drag.workspaceFrame,
                  let leaderFrame = try? session.access.frame(drag.element),
                  WindowGeometry.fits(leaderFrame, requested: drag.startFrame, tolerance: 1)
            else { return }
        }
        startManagedWindowDrag(ManagedWindowDrag(
            id: managed.id, element: element, windowID: windowID,
            processID: managed.candidate.application.processIdentifier, startFrame: aligned,
            startWindowServerFrame: aligned, workspaceFrame: window.frame,
            followerFrames: captureFollowerFrames(excluding: managed.id),
            pane: geometry.pane, workspaceContent: geometry.workspaceContent
        ))
        updateManagedWindowDrag(with: frame, mouseButtonDown: true)
    }

    var isTrackingManagedWindowDrag: Bool { managedWindowDrag != nil }
    var managedWindowDragWindowID: CGWindowID? { managedWindowDrag?.windowID }

    func updateManagedWindowDrag(using windows: [WindowServerWindow], mouseButtonDown: Bool) {
        guard let drag = managedWindowDrag, mouseButtonDown,
              let window = windows.first(where: { $0.id == drag.windowID && $0.processID == drag.processID })
        else { return }
        concealDraggedWindowPane(stackedWindows: windows)
        updateManagedWindowDrag(using: window, mouseButtonDown: mouseButtonDown)
    }

    func updateManagedWindowDrag(using window: WindowServerWindow, mouseButtonDown: Bool) {
        guard let drag = managedWindowDrag, mouseButtonDown,
              window.id == drag.windowID, window.processID == drag.processID
        else { return }
        if drag.inFrontOfWorkspace == nil {
            concealDraggedWindowPane(stackedWindows: (try? WindowAccess.windowServerWindows()) ?? [])
        }
        // Move each edge of the AX frame as far as the WindowServer frame's, which can differ by rounding.
        let start = drag.startFrame
        let sample = window.frame
        let sampleStart = drag.startWindowServerFrame
        let minX = start.minX + sample.minX - sampleStart.minX
        let minY = start.minY + sample.minY - sampleStart.minY
        let maxX = start.maxX + sample.maxX - sampleStart.maxX
        let maxY = start.maxY + sample.maxY - sampleStart.maxY
        updateManagedWindowDrag(
            with: CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY),
            mouseButtonDown: mouseButtonDown
        )
    }

    /// Moves or resizes the workspace along with the window being dragged.
    private func updateManagedWindowDrag(with frame: CGRect, mouseButtonDown: Bool) {
        guard let drag = managedWindowDrag, mouseButtonDown, frame.width > 0, frame.height > 0 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard let frame = managedWindowFollowThrottle.submit(frame, at: now) else {
            scheduleManagedWindowFollowFlush()
            return
        }
        applyManagedWindowDragFrame(frame, drag: drag)
    }

    private func scheduleManagedWindowFollowFlush() {
        guard !managedWindowFollowFlushScheduled,
              let delay = managedWindowFollowThrottle.timeUntilNextFrame(at: ProcessInfo.processInfo.systemUptime)
        else { return }
        managedWindowFollowFlushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.managedWindowFollowFlushScheduled = false
            guard let drag = self.managedWindowDrag,
                  let frame = self.managedWindowFollowThrottle.flush(at: ProcessInfo.processInfo.systemUptime)
            else { return }
            self.applyManagedWindowDragFrame(frame, drag: drag)
        }
    }

    private func applyManagedWindowDragFrame(_ frame: CGRect, drag: ManagedWindowDrag) {
        session.refreshSpacePlacement()
        guard managedWindowDrag?.id == drag.id, !session.windowsOnOtherSpaces.contains(drag.id) else { return }
        if let last = lastManagedWindowFollowFrame,
           abs(frame.minX - last.minX) + abs(frame.minY - last.minY)
           + abs(frame.maxX - last.maxX) + abs(frame.maxY - last.maxY) < 1
        { return }
        lastManagedWindowFollowFrame = frame
        let start = drag.startFrame
        let widthChange = abs(frame.width - start.width)
        let heightChange = abs(frame.height - start.height)
        if drag.pressedInside, let untiled = tiledManagedWindows[drag.id] {
            // macOS gives a tiled window dragged by its title bar back its size from before the tile, animating it and
            // moving it around the pointer; sizes on the way can come within rounding of that size.
            if abs(frame.width - untiled.windowSize.width) <= 2, abs(frame.height - untiled.windowSize.height) <= 2 {
                return untileDraggedWindow(at: frame, untiled: untiled)
            }
            if widthChange > 2 || heightChange > 2 { return }
        }
        if widthChange <= 2, heightChange <= 2 {
            let offset = CGVector(dx: frame.minX - start.minX, dy: frame.minY - start.minY)
            if hypot(offset.dx, offset.dy) >= 4 || session.isLiveFollowMoveActive {
                applyLiveManagedWindowMove(offset, leaderFrame: frame, drag: drag)
            } else {
                applyLiveManagedWindowInteraction(nil)
            }
        } else if widthChange <= Self.frameRounding.width, heightChange <= Self.frameRounding.height {
            // Too small to tell from an app rounding the size.
            applyLiveManagedWindowInteraction(nil)
        } else {
            let interaction = classifyManagedWindowInteraction(
                start: start, current: frame, pane: drag.pane, workspaceContent: drag.workspaceContent
            )
            switch interaction {
            case .resizeWorkspace, .moveDivider:
                applyLiveManagedWindowInteraction(interaction)
            default:
                // Keep the last shape until the resize can be told apart again.
                break
            }
        }
    }

    private func applyLiveManagedWindowMove(_ offset: CGVector, leaderFrame: CGRect, drag: ManagedWindowDrag) {
        guard !suspended, picker == nil, !quitting else { return }
        if drag.inFrontOfWorkspace == nil {
            concealDraggedWindowPane(stackedWindows: (try? WindowAccess.windowServerWindows()) ?? [])
        }
        session.beginLiveFollowMove(excluding: drag.id)
        guard managedWindowDrag?.id == drag.id, !session.windowsOnOtherSpaces.contains(drag.id) else { return }
        window.moveWorkspace(to: NSPoint(
            x: drag.workspaceFrame.minX + offset.dx,
            y: drag.workspaceFrame.minY - offset.dy
        ))
        managedWindowDrag?.liveInteraction = nil
        let move = session.followMove(by: offset, excluding: drag.id)
        guard managedWindowDrag?.id == drag.id else { return }
        liveFollowFrames = move.frames
        liveFollowLeaderFrame = leaderFrame
        let generation = liveFollowGeneration ?? liveWindowMover.beginGeneration()
        if liveFollowGeneration == nil {
            liveFollowSampledGeneration = nil
            liveFollowSampledFrames.removeAll()
            liveFollowAcknowledgedFrames.removeAll()
        }
        liveFollowGeneration = generation
        for request in move.requests {
            liveWindowMover.submit(
                processID: request.processID, windowID: request.windowID, element: request.element,
                position: request.frame.origin, generation: generation
            ) { [weak self] error in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.liveWindowMover.complete(
                        processID: request.processID, windowID: request.windowID,
                        position: request.frame.origin, generation: generation
                    )
                    if let error {
                        WindowAccess.logger.error(
                            "Could not move a managed window during live follow: \(error.localizedDescription, privacy: .public)"
                        )
                    }
                    guard self.liveFollowGeneration == generation else { return }
                    if let error {
                        self.session.liveFollowWriteFailed(for: request.managedID, frame: request.frame)
                        if !self.reportedLiveFollowWriteFailure {
                            self.reportedLiveFollowWriteFailure = true
                            self.showNotice(.attention(error.localizedDescription))
                        }
                    } else {
                        self.liveFollowAcknowledgedFrames[request.windowID] = WindowServerWindow(
                            id: request.windowID, processID: request.processID, frame: request.frame
                        )
                    }
                    if self.session.liveFollowWindowIDs.contains(where: { $0.windowID == request.windowID }) {
                        self.scheduleLiveFollowCoverageRefresh(generation: generation)
                    }
                }
            }
        }
        refreshLiveFollowCoverage()
        liveWindowMover.startPendingWrites()
    }

    private func restoreFollowedWindowsAfterSpaceTransfer(_ drag: ManagedWindowDrag) {
        endLiveFollowMove(waitForPendingWrites: false)
        managedWindowDrag = nil
        settlingManagedWindowID = nil
        releasedManagedWindowMove = nil
        tiledManagedWindows[drag.id] = nil
        workspaceFrameInteractionActive = false
        workspaceFrameInteractionStartFrame = nil
        // Raising the windows left behind would switch back to their desktop, taking the carried window along.
        deferringWorkspaceSync = true
        window.setWorkspaceFrame(drag.workspaceFrame)
        deferringWorkspaceSync = false
        settledSyncGeneration += 1
        // The carried window can still be between desktops, not yet known to be on another one.
        session.realign(raiseWindows: false, excluding: drag.id)

        let generation = liveWindowMover.beginGeneration()
        for (id, frame) in drag.followerFrames where !session.windowsOnOtherSpaces.contains(id) {
            guard let managed = session.managedByID[id],
                  let windowID = session.windowNumber(of: managed)
            else { continue }
            liveWindowMover.submit(
                processID: managed.candidate.application.processIdentifier,
                windowID: windowID,
                element: managed.candidate.element,
                position: frame.origin,
                generation: generation
            ) { [weak self] error in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.liveWindowMover.complete(
                        processID: managed.candidate.application.processIdentifier,
                        windowID: windowID,
                        position: frame.origin,
                        generation: generation
                    )
                    guard let error else { return }
                    WindowAccess.logger.error(
                        "Could not restore a followed window after a Space transfer: \(error.localizedDescription, privacy: .public)"
                    )
                    self.showNotice(.attention(error.localizedDescription))
                }
            }
        }
        liveWindowMover.startPendingWrites()
    }

    private func endLiveFollowMove(waitForPendingWrites: Bool) {
        if waitForPendingWrites {
            _ = liveWindowMover.waitUntilIdle(timeout: 0.05)
        }
        if liveFollowGeneration != nil { liveWindowMover.advanceGeneration() }
        liveFollowGeneration = nil
        liveFollowFrames = [:]
        liveFollowLeaderFrame = nil
        liveFollowSampledGeneration = nil
        liveFollowSampledFrames.removeAll()
        liveFollowAcknowledgedFrames.removeAll()
        session.endLiveFollowMove()
    }

    private func scheduleLiveFollowCoverageRefresh(generation: UInt64) {
        guard liveFollowCoverageRefreshThrottle.schedule(for: generation) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 120) { [weak self] in
            guard let self, self.liveFollowCoverageRefreshThrottle.finish(for: generation),
                  self.liveFollowGeneration == generation
            else { return }
            self.refreshLiveFollowCoverage()
        }
    }

    private func refreshLiveFollowCoverage() {
        guard let drag = managedWindowDrag, let leaderFrame = liveFollowLeaderFrame else { return }
        let visibleWindows = session.liveFollowWindowIDs
        let windowIDs = visibleWindows.map(\.windowID)
            + (drag.inFrontOfWorkspace == false ? [drag.windowID] : [])
        let expectedPositions = liveWindowMover.expectedPositions(for: windowIDs)
        var renderedWindows = liveFollowSampledFrames
        renderedWindows.merge(liveFollowAcknowledgedFrames) { _, acknowledged in acknowledged }
        if let generation = liveFollowGeneration, liveFollowSampledGeneration != generation {
            liveFollowSampledGeneration = generation
            do {
                for sample in try liveFollowWindowServerSamples(windowIDs) {
                    liveFollowSampledFrames[sample.id] = sample
                    renderedWindows[sample.id] = sample
                }
            } catch {
                managedWindowDragSamplingFailed(error)
            }
        }
        if drag.inFrontOfWorkspace == false {
            renderedWindows[drag.windowID] = WindowServerWindow(
                id: drag.windowID, processID: drag.processID, frame: leaderFrame
            )
        }
        let managedByID = Dictionary(uniqueKeysWithValues: visibleWindows.map { ($0.managedID, $0) })
        let screenTop = NSScreen.screens.first?.frame.maxY ?? 0
        var coverage: [Int: CGRect] = [:]
        for (index, id) in session.cells.enumerated() {
            guard let id else { continue }
            let requested = id == drag.id ? leaderFrame : liveFollowFrames[id]
            let windowID = id == drag.id ? drag.windowID : managedByID[id]?.windowID
            let processID = id == drag.id ? drag.processID : managedByID[id]?.processID
            guard let requested, let windowID, let processID,
                  let rendered = renderedWindows[windowID], rendered.processID == processID,
                  let confirmedCoverage = WindowGeometry.confirmedCoverage(
                      for: requested, renderedFrames: [rendered.frame]
                  )
            else { continue }
            var confirmed = confirmedCoverage
            for position in expectedPositions[windowID] ?? [] {
                confirmed = confirmed.intersection(CGRect(origin: position, size: requested.size))
            }
            guard !confirmed.isNull, !confirmed.isEmpty else { continue }
            coverage[index] = WindowGeometry.screenRect(from: confirmed, primaryScreenTop: screenTop)
        }
        workspace.presentFrames(coverage)
    }

    /// Gives the workspace back its size from before its window's tile once macOS gave the dragged window back its own,
    /// placing it around the window, and follows the rest of the drag from there.
    private func untileDraggedWindow(at frame: CGRect, untiled: UntiledShape) {
        guard let drag = managedWindowDrag, let restored = untiledWorkspaceFrame(untiled, at: frame) else { return }
        tiledManagedWindows[drag.id] = nil
        window.setWorkspaceFrame(restored)
        guard let geometry = paneGeometry(for: drag.id) else { return }
        // Later WindowServer samples are measured from the one matching `frame`.
        let start = drag.startFrame
        let sampleStart = drag.startWindowServerFrame
        let minX = sampleStart.minX + frame.minX - start.minX
        let minY = sampleStart.minY + frame.minY - start.minY
        let maxX = sampleStart.maxX + frame.maxX - start.maxX
        let maxY = sampleStart.maxY + frame.maxY - start.maxY
        managedWindowDrag = ManagedWindowDrag(
            id: drag.id, element: drag.element, windowID: drag.windowID, processID: drag.processID,
            startFrame: frame, startWindowServerFrame: CGRect(
                x: minX,
                y: minY,
                width: maxX - minX,
                height: maxY - minY
            ),
            workspaceFrame: window.frame, followerFrames: drag.followerFrames,
            pane: geometry.pane, workspaceContent: geometry.workspaceContent,
            inFrontOfWorkspace: drag.inFrontOfWorkspace, pressedInside: drag.pressedInside
        )
    }

    /// Keeps the dragged window's pane opaque while the window is drawn in front of the workspace: the workspace lags
    /// behind the window, so the pane's aperture would otherwise show the windows behind the workspace.
    /// `windows` is the WindowServer list, front to back.
    private func concealDraggedWindowPane(stackedWindows windows: [WindowServerWindow]) {
        guard let drag = managedWindowDrag else { return }
        let workspaceID = CGWindowID(window.windowNumber)
        if let leader = windows.firstIndex(where: { $0.id == drag.windowID && $0.processID == drag.processID }),
           let workspaceIndex = windows.firstIndex(where: { $0.id == workspaceID })
        {
            managedWindowDrag?.inFrontOfWorkspace = leader < workspaceIndex
        } else if drag.inFrontOfWorkspace == nil {
            managedWindowDrag?.inFrontOfWorkspace = false
        }
        let cells: Set<Int> =
            managedWindowDrag?.inFrontOfWorkspace == true
                ? Set(session.cells.firstIndex(of: drag.id).map { [$0] } ?? [])
                : []
        guard workspace.concealedGridCells != cells else { return }
        workspace.concealedGridCells = cells
        workspace.refreshCoverage()
    }

    /// Shapes the workspace for the dragged window's move, resize or divider move, measured from the drag's start.
    /// Only the dragged window's pane changes size: its inner edges that are not being dragged stay where they were.
    private func applyLiveManagedWindowInteraction(_ interaction: ManagedWindowInteraction?, offset: CGVector = .zero) {
        guard let drag = managedWindowDrag else { return }
        endLiveFollowMove(waitForPendingWrites: true)
        // Notifications can move the workspace before the WindowServer list was sampled for this drag.
        if drag.inFrontOfWorkspace == nil {
            concealDraggedWindowPane(stackedWindows: (try? WindowAccess.windowServerWindows()) ?? [])
        }
        var frame = drag.workspaceFrame.offsetBy(dx: offset.dx, dy: -offset.dy)
        var dividerEdge: WorkspaceResizeEdges = []
        var dividerDelta: CGFloat = 0
        switch interaction {
        case .resizeWorkspace(let edges, let delta)?:
            frame = WorkspaceResize.resizedFrame(
                from: drag.workspaceFrame,
                delta: delta,
                edges: edges,
                minimumSize: window.minSize,
                maximumTop: window.screen?.visibleFrame.maxY ?? .greatestFiniteMagnitude
            )
        case .moveDivider(let edge, let delta)?:
            dividerEdge = edge
            dividerDelta = delta
        default:
            break
        }
        let pane = drag.pane.offsetBy(dx: offset.dx, dy: offset.dy)
        var changed = frame != window.frame
        deferringWorkspaceSync = true
        window.setWorkspaceFrame(frame)
        for edge in [WorkspaceResizeEdges.left, .right, .top, .bottom]
            where Self.isInnerEdge(edge, of: drag.pane, in: drag.workspaceContent) {
            let position = Self.position(of: edge, in: pane) + (edge == dividerEdge ? dividerDelta : 0)
            if movePaneEdge(edge, of: drag.id, to: position) { changed = true }
        }
        deferringWorkspaceSync = false
        managedWindowDrag?.liveInteraction = interaction
        guard changed, !suspended, picker == nil, !quitting else { return }
        workspace.refreshCoverage()
        syncManagedWindows()
    }

    /// Moves an inner edge of a window's pane to a screen position in Accessibility coordinates.
    @discardableResult
    private func movePaneEdge(_ edge: WorkspaceResizeEdges, of id: UUID, to position: CGFloat) -> Bool {
        guard let paneIndex = session.cells.firstIndex(of: id), let pane = targetFrames()[paneIndex] else {
            return false
        }
        let delta = position - Self.position(of: edge, in: pane)
        guard abs(delta) >= 0.5 else { return false }
        return workspace.stage.resizePaneBoundary(at: paneIndex, edge: edge, by: delta)
    }

    /// Keeps a resized window's pane edges that were not dragged where they were before the resize.
    private func keepUndraggedPaneEdges(
        of id: UUID, resized edges: WorkspaceResizeEdges, pane: CGRect, workspaceContent: CGRect
    ) {
        for edge in [WorkspaceResizeEdges.left, .right, .top, .bottom]
            where !edges.contains(edge) && Self.isInnerEdge(edge, of: pane, in: workspaceContent) {
            movePaneEdge(edge, of: id, to: Self.position(of: edge, in: pane))
        }
    }

    private static func position(of edge: WorkspaceResizeEdges, in frame: CGRect) -> CGFloat {
        switch edge {
        case .left: frame.minX
        case .right: frame.maxX
        case .top: frame.minY
        default: frame.maxY
        }
    }

    private static func isInnerEdge(
        _ edge: WorkspaceResizeEdges,
        of pane: CGRect,
        in workspaceContent: CGRect
    ) -> Bool {
        abs(position(of: edge, in: pane) - position(of: edge, in: workspaceContent)) > 1
    }

    private func paneGeometry(for id: UUID) -> (pane: CGRect, workspaceContent: CGRect)? {
        let targets = targetFrames()
        guard let paneIndex = session.cells.firstIndex(of: id), let pane = targets[paneIndex] else { return nil }
        let workspaceContent = targets.values.reduce(CGRect.null) { $0.union($1) }
        return workspaceContent.isNull ? nil : (pane, workspaceContent)
    }

    private static let frameRounding = CGSize(width: 12, height: 20)

    private func classifyManagedWindowInteraction(
        start: CGRect, current: CGRect, pane: CGRect, workspaceContent: CGRect, isLateFrameRequest: Bool = false
    ) -> ManagedWindowInteraction {
        guard let primaryScreen = NSScreen.screens.first else { return .ignore }
        let visibleFrames = NSScreen.screens.map {
            WindowGeometry.accessibilityRect(from: $0.visibleFrame, primaryScreenTop: primaryScreen.frame.maxY)
        }
        // Frame history includes the window's position before a fit. Zooming again can legitimately return to
        // that exact screen frame; a previous near-screen-sized pane must still be treated as a late write.
        if isLateFrameRequest,
           !visibleFrames.contains(where: { WindowGeometry.fits(current, requested: $0, tolerance: 1) })
        { return .ignore }
        let interaction = ManagedWindowInteractionClassifier.classify(
            start: start,
            current: current,
            pane: pane,
            workspaceContent: workspaceContent,
            screenVisibleFrames: visibleFrames,
            roundingTolerance: Self.frameRounding
        )
        // A window that moved one edge a little was resized, not moved; it is put back into its pane.
        if case .move = interaction,
           abs(current.width - start.width) > 2 || abs(current.height - start.height) > 2
        { return .ignore }
        return interaction
    }

    /// Changes the workspace to match a managed window's move, resize or zoom. Returns false when it did not change.
    private func applyManagedWindowInteraction(
        _ interaction: ManagedWindowInteraction, id: UUID, workspaceFrame: NSRect, pane: CGRect,
        workspaceContent: CGRect
    ) -> Bool {
        switch interaction {
        case .maximize:
            settledSyncGeneration += 1
            if window.isZoomed {
                session.realign(raiseWindows: false)
            } else {
                // The zoom animates synchronously; the window is fitted into its new pane once it ends.
                zoomLeaderID = id
                window.toggleMaximize()
                zoomLeaderID = nil
                session.realign(raiseWindows: false)
            }
        case .move(let offset):
            window.setWorkspaceFrame(workspaceFrame.offsetBy(dx: offset.dx, dy: -offset.dy))
            settledSyncGeneration += 1
            session.realign(raiseWindows: false)
        case .resizeWorkspace(let edges, let delta):
            deferringWorkspaceSync = true
            window.setWorkspaceFrame(WorkspaceResize.resizedFrame(
                from: workspaceFrame,
                delta: delta,
                edges: edges,
                minimumSize: window.minSize,
                maximumTop: window.screen?.visibleFrame.maxY ?? .greatestFiniteMagnitude
            ))
            keepUndraggedPaneEdges(of: id, resized: edges, pane: pane, workspaceContent: workspaceContent)
            deferringWorkspaceSync = false
            workspace.refreshCoverage()
            session.realign(raiseWindows: false)
        case .moveDivider(let edge, let delta):
            guard movePaneEdge(edge, of: id, to: Self.position(of: edge, in: pane) + delta) else { return false }
            session.realign(raiseWindows: false)
        case .ignore:
            return false
        }
        return true
    }

    func managedWindowDragSamplingFailed(_ error: Error) {
        guard managedWindowDrag != nil, !reportedManagedWindowDragSamplingFailure else { return }
        reportedManagedWindowDragSamplingFailure = true
        WindowAccess.logger
            .error("Could not sample managed-window movement: \(error.localizedDescription, privacy: .public)")
        showNotice(.attention(error.localizedDescription))
    }

    func finishManagedWindowDrag() {
        session.refreshSpacePlacement(force: true)
        guard let drag = managedWindowDrag else { return }
        endLiveFollowMove(waitForPendingWrites: true)
        reportedManagedWindowDragSamplingFailure = false
        guard managedWindowMoveAction == .follow,
              !suspended, !quitting, !window.isMiniaturized, picker == nil, window.attachedSheet == nil
        else {
            managedWindowDrag = nil
            return
        }
        // The window is being carried to the desktop shown instead of the workspace's, and its app can be too busy to
        // report its frame meanwhile; the workspace and its other windows stay where they were.
        if !session.isWorkspaceOnShownSpace {
            session.assumeOnOtherSpace(drag.id)
            restoreFollowedWindowsAfterSpaceTransfer(drag)
            workspace.updateTabs(tabItems())
            return
        }
        var settles = drag.liveInteraction != nil || window.frame != drag.workspaceFrame
        let moved = drag.liveInteraction == nil && window.frame != drag.workspaceFrame
        var movedWorkspaceWithLeader = false
        let untiled = tiledManagedWindows[drag.id] ?? untiledShape(of: drag)
        let tileDeadline = ProcessInfo.processInfo.systemUptime + Self.releasedManagedWindowTileInterval
        do {
            let frame = try session.access.frame(drag.element)
            if drag.pressedInside, tiledManagedWindows[drag.id] != nil,
               abs(frame.width - drag.startFrame.width) > 2 || abs(frame.height - drag.startFrame.height) > 2
            {
                // macOS is still giving the tiled window back its size from before the tile; follow it once it settles.
                releasedManagedWindowMove = (drag.id, untiled, tileDeadline, frame)
                settles = true
            } else {
                let interaction = classifyManagedWindowInteraction(
                    start: drag.startFrame, current: frame, pane: drag.pane, workspaceContent: drag.workspaceContent
                )
                switch interaction {
                case .move(let offset):
                    movedWorkspaceWithLeader = true
                    applyLiveManagedWindowInteraction(nil, offset: offset)
                    // macOS tiles a window dropped on a screen edge after the release, and setting the dropped window's
                    // frame now would fight that; it is compared with its pane once the frames settle.
                    settledSyncGeneration += 1
                    session.realign(raiseWindows: false, excluding: drag.id)
                    releasedManagedWindowMove = (drag.id, untiled, tileDeadline, frame)
                    settles = true
                case .resizeWorkspace, .moveDivider:
                    // The app may still be resizing the window, so leave it alone until it settles.
                    applyLiveManagedWindowInteraction(interaction)
                    settles = true
                case .maximize:
                    applyLiveManagedWindowInteraction(nil)
                    settles = true
                case .ignore:
                    if moved {
                        // macOS can already be tiling the window dropped on a screen edge, so the workspace stays where
                        // the window was dropped until it settles.
                        releasedManagedWindowMove = (drag.id, untiled, tileDeadline, frame)
                    } else if settles {
                        applyLiveManagedWindowInteraction(nil)
                    }
                }
            }
        } catch {
            WindowAccess.logger
                .error("Could not follow managed window: \(error.localizedDescription, privacy: .public)")
            showNotice(.attention(L("管理ウィンドウの位置を取得できませんでした。ペインに戻します。")))
            if settles { applyLiveManagedWindowInteraction(nil) }
        }
        managedWindowDrag = nil
        if movedWorkspaceWithLeader, !session.windowsOnOtherSpaces.contains(drag.id) {
            pendingSpaceTransferRollback = (
                drag, ProcessInfo.processInfo.systemUptime + Self.spaceTransferRollbackInterval
            )
        }
        if settles {
            settlingManagedWindowID = drag.id
            // Its last synced frame is stale; a press before it settles compares it with its new pane.
            session.expectPaneFrame(for: drag.id)
        }
        // Resizes and zooms can finish after the release, and a press outside a window's edge can reach the window
        // behind it, so decide once the frames settle.
        windowsChangedOutsideWorkspace()
    }

    func cancelManagedWindowDrag() {
        finishManagedWindowDrag()
    }

    func applicationDidBecomeFrontmost(_ application: NSRunningApplication) {
        guard session.windows
            .contains(where: { $0.candidate.application.processIdentifier == application.processIdentifier })
        else { return }
        refreshWindowObservers()
        focusedWindowChanged(for: application.processIdentifier)
    }

    private func focusedWindowChanged(for processIdentifier: pid_t) {
        guard !quitting,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier,
              let application = session.windows.first(where: {
                  $0.candidate.application.processIdentifier == processIdentifier
              })?.candidate.application,
              let focused = WindowAccess.focusedWindow(application)
        else { return }
        followFocusedWindow(focused)
    }

    func followFocusedWindow(_ focused: AXUIElement) {
        revealTabBarOnSelectionChange { session.observeFocusedWindow(focused) }
    }

    private func revealTabBarOnSelectionChange(_ select: () -> Void) {
        // Presenting the selected window can order its workspace front during the change.
        let wasEligible = canRevealAutoHiddenTabBar
        let previous = session.selectedTabEntry
        select()
        if wasEligible, let selected = session.selectedTabEntry, selected != previous {
            revealAutoHiddenTabBarTemporarily()
        }
    }

    func showNotice(_ notice: WorkspaceNotice) {
        // The warning mark leaves the panes alone, so nothing is refitted; an auto-hidden tab bar shows it briefly.
        if workspace.showNotice(notice) { revealAutoHiddenTabBarTemporarily() }
    }

    // MARK: Actions

    func focusPane(at point: NSPoint) {
        guard !suspended, !quitting, picker == nil,
              window.isVisible, !window.isMiniaturized
        else { return }
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        for (index, area) in workspace.gridAreas.enumerated() {
            guard session.cells.indices.contains(index), let id = session.cells[index],
                  let managed = session.windows.first(where: { $0.id == id }),
                  managed.candidate.application.processIdentifier == frontPID
            else { continue }
            let rect = window.convertToScreen(area.convert(area.bounds, to: nil))
            if rect.contains(point) {
                // Clicking a managed window directly must also bring this workspace's backdrop above other workspaces'.
                window.orderFront(nil)
                if session.isSplit {
                    revealTabBarOnSelectionChange { session.focusVisibleWindow(id) }
                }
                return
            }
        }
    }

    func toggleSplit() {
        let size = workspace.stage.displayedGridSize ?? session.gridSize
        session.setGrid(WorkspaceGridSize(columns: size.columns == 2 ? 1 : 2, rows: size.rows))
    }

    func toggleStackedSplit() {
        let size = workspace.stage.displayedGridSize ?? session.gridSize
        session.setGrid(WorkspaceGridSize(columns: size.columns, rows: size.rows == 2 ? 1 : 2))
    }

    private func splitPane(at index: Int, axis: PaneLayout.Axis) {
        session.splitPane(at: index, axis: axis, currentLayout: workspace.stage.paneLayout)
    }

    func activePaneMenu() -> NSMenu { workspace.paneMenu(for: session.activeCell) }

    func restoreLayout(_ saved: SavedWorkspace) {
        setTabBarPosition(saved.tabBarPosition ?? .top)
        setAutoHideTabs(saved.autoHideTabs ?? false)
        if let layout = saved.paneLayout {
            session.setCustomLayout(layout)
        } else if let grid = saved.gridSize {
            session.setGrid(grid)
        }
        session.setPinnedCells(saved.pinnedPanes ?? [])
    }

    /// The workspace's record for the saved layout: the normal panes and each combined tab.
    func savedWorkspace() -> SavedWorkspace {
        let windows = session.windows.filter { $0.candidate.application.bundleIdentifier != nil }
        let base = session.basePaneState
        let groups = session.paneGroupStates.compactMap { _, state -> SavedPaneGroup? in
            let cells = state.cells.map { id in id.flatMap { id in windows.firstIndex { $0.id == id } } }
            guard cells.contains(where: { $0 != nil }) else { return nil }
            return SavedPaneGroup(
                columns: state.gridSize.columns, rows: state.gridSize.rows, paneLayout: state.customLayout,
                cells: cells, activeCell: state.activeCell, pinnedPanes: state.pinnedCells.sorted(),
                customTabName: state.customTabName
            )
        }
        return SavedWorkspace(
            name: name,
            windows: windows.map {
                SavedWindow(
                    bundleID: $0.candidate.application.bundleIdentifier ?? "", title: $0.candidate.title,
                    frame: $0.originalFrame, isTabPinned: session.isTabPinned($0.id), customTabName: $0.customTabName
                )
            },
            columns: base.gridSize.columns, rows: base.gridSize.rows, autoHideTabs: autoHideTabs,
            paneLayout: base.customLayout, pinnedPanes: base.pinnedCells.sorted(), tabBarPosition: tabBarPosition,
            autoGroupBundleIDs: autoGroupBundleIDs.isEmpty ? nil : autoGroupBundleIDs,
            paneGroups: groups.isEmpty ? nil : groups,
            selectedWindowIndex: session.selectedID.flatMap { selectedID in
                windows.firstIndex { $0.id == selectedID }
            },
            frame: window.frame
        )
    }

    /// Reopens the workspace where it was, before its windows are restored into panes sized for that frame.
    func restoreFrame(_ saved: SavedWorkspace) {
        guard let frame = saved.frame,
              let restored = WindowGeometry.restoredFrame(
                  frame, visibleFrames: NSScreen.screens.map(\.visibleFrame), minimumSize: window.minSize
              )
        else { return }
        window.setFrame(restored, display: true)
    }

    func restoreSelectedWindow(_ saved: SavedWorkspace, windows: [WindowCandidate], matches: [Int: Int]) {
        guard let savedIndex = saved.selectedWindowIndex,
              let candidateIndex = matches[savedIndex],
              windows.indices.contains(candidateIndex),
              let id = session.windows.first(where: { $0.candidate.isSameWindow(as: windows[candidateIndex]) })?.id
        else { return }
        session.select(id)
    }

    func restoreTabNamesAndPins(_ saved: SavedWorkspace, windows: [WindowCandidate], matches: [Int: Int]) {
        for (savedIndex, candidateIndex) in matches.sorted(by: { $0.key < $1.key }) {
            guard saved.windows.indices.contains(savedIndex),
                  saved.windows[savedIndex].customTabName != nil || saved.windows[savedIndex].isTabPinned == true,
                  windows.indices.contains(candidateIndex),
                  let id = session.windows.first(where: {
                      $0.candidate.isSameWindow(as: windows[candidateIndex])
                  })?.id
            else { continue }
            let entry = saved.windows[savedIndex]
            session.setCustomTabName(entry.customTabName, for: id)
            if entry.isTabPinned == true { session.setTabPinned(true, for: id) }
        }
    }

    /// Recreates saved combined tabs once the restored windows are tabs.
    /// `matches` maps saved window indices to indices in `windows`.
    func restorePaneGroups(_ saved: SavedWorkspace, windows: [WindowCandidate], matches: [Int: Int]) {
        guard let groups = saved.paneGroups, !groups.isEmpty else { return }
        let ids = matches.compactMapValues { index -> UUID? in
            guard windows.indices.contains(index) else { return nil }
            return session.windows.first { $0.candidate.isSameWindow(as: windows[index]) }?.id
        }
        session.restorePaneGroups(groups.map { group in
            PaneState(
                gridSize: WorkspaceGridSize(columns: group.columns, rows: group.rows),
                customLayout: group.paneLayout,
                cells: group.cells.map { $0.flatMap { ids[$0] } },
                activeCell: group.activeCell,
                pinnedCells: Set(group.pinnedPanes),
                lastUnpinnedCell: group.activeCell,
                assignments: [:], customTabName: group.customTabName
            )
        })
    }

    var tabBarPosition: TabBarPosition { workspace.tabBarPosition }

    func setShortensCommonTabPrefixes(_ enabled: Bool) {
        workspace.shortensCommonTabPrefixes = enabled
    }

    func setUnderlaysTabIcons(_ enabled: Bool) {
        workspace.underlaysTabIcons = enabled
    }

    func setUnderlaidTabIconOpacity(_ opacity: CGFloat) {
        workspace.underlaidTabIconOpacity = opacity
    }

    func setHidesTabIcons(_ enabled: Bool) {
        workspace.hidesTabIcons = enabled
    }

    func setGroupsTabsByApp(_ enabled: Bool) {
        guard workspace.groupsTabsByApp != enabled else { return }
        cancelTabPreview()
        tabHoverSwitchPolicy = TabHoverSwitchPolicy()
        workspace.groupsTabsByApp = enabled
        session.groupsTabsByAppIcon = enabled
        workspace.layoutSubtreeIfNeeded()
        syncIfVisible()
    }

    func setColorsTabsByApp(_ enabled: Bool) {
        workspace.colorsTabsByApp = enabled
    }

    func setShowsTabPanda(_ enabled: Bool) {
        workspace.showsTabPanda = enabled
    }

    func setTabAppColorStyle(_ style: TabAppColorStyle) {
        workspace.tabAppColorStyle = style
    }

    func setShowsCloseButtonOnActiveTab(_ enabled: Bool) {
        workspace.showsCloseButtonOnActiveTab = enabled
    }

    func setShowsTabIconsOnly(_ enabled: Bool) {
        guard workspace.showsTabIconsOnly != enabled else { return }
        workspace.showsTabIconsOnly = enabled
        workspace.layoutSubtreeIfNeeded()
        // Narrower tabs can fold a wrapped second row, which changes the pane area.
        syncIfVisible()
    }

    func setWrapsCrowdedTabs(_ enabled: Bool) {
        guard workspace.wrapsCrowdedTabs != enabled else { return }
        workspace.wrapsCrowdedTabs = enabled
        workspace.layoutSubtreeIfNeeded()
        syncIfVisible()
    }

    func setCompactTabBar(_ enabled: Bool) {
        guard workspace.compactTabBar != enabled else { return }
        workspace.compactTabBar = enabled
        workspace.layoutSubtreeIfNeeded()
        // A shorter tab bar gives the panes more room.
        syncIfVisible()
    }

    func setTabBarOpacity(_ opacity: CGFloat) {
        workspace.tabBarOpacity = opacity
    }

    var verticalTabBarWidth: CGFloat { workspace.verticalTabBarWidth }

    func setVerticalTabBarWidth(_ width: CGFloat) {
        guard width.isFinite,
              width >= CGFloat(VerticalTabBarWidthSettings.pointRange.lowerBound),
              width <= CGFloat(VerticalTabBarWidthSettings.pointRange.upperBound)
        else {
            WindowAccess.logger.error("Invalid vertical tab bar width: \(width, privacy: .public)")
            return
        }
        guard workspace.verticalTabBarWidth != width else { return }
        workspace.setVerticalTabBarWidth(width)
        workspace.layoutSubtreeIfNeeded()
        syncIfVisible()
    }

    func setTabBarPosition(_ position: TabBarPosition) {
        guard position != tabBarPosition else { return }
        workspace.setTabBarPosition(position)
        tabBarHoverStart = nil
        syncIfVisible()
        onSessionChange?(self)
    }

    func setSnapsToScreenEdges(_ enabled: Bool) {
        workspace.snapsToScreenEdges = enabled
    }

    func setEqualizesPanesOnDividerDoubleClick(_ enabled: Bool) {
        workspace.stage.equalizesOnDividerDoubleClick = enabled
    }

    /// The menu of the divider at a point in AppKit screen coordinates, if any.
    func paneDividerMenu(at point: NSPoint) -> NSMenu? {
        guard !suspended, !quitting, picker == nil, window.isVisible, !window.isMiniaturized else { return nil }
        let stage = workspace.stage
        return stage.dividerMenu(at: stage.convert(window.convertPoint(fromScreen: point), from: nil))
    }

    func setSnapsPaneDividersToRatios(_ enabled: Bool) {
        workspace.stage.snapsDividersToRatios = enabled
    }

    var paneDividerWidth: CGFloat { workspace.stage.dividerThickness }

    func setPaneDividerWidth(_ width: CGFloat) {
        guard width.isFinite,
              width >= CGFloat(PaneDividerWidthSettings.pointRange.lowerBound),
              width <= CGFloat(PaneDividerWidthSettings.pointRange.upperBound)
        else {
            WindowAccess.logger.error("Invalid pane divider width: \(width, privacy: .public)")
            return
        }
        guard workspace.stage.dividerThickness != width else { return }
        session.paneDividerThickness = width
        workspace.stage.setDividerThickness(width)
        workspace.layoutSubtreeIfNeeded()
        syncIfVisible()
    }

    func setShowsAudioIndicators(_ enabled: Bool) {
        guard showsAudioIndicators != enabled else { return }
        showsAudioIndicators = enabled
        guard !quitting else { return }
        workspace.updateTabs(tabItems())
    }

    func tabBarPositionMenu() -> NSMenu {
        let menu = NSMenu()
        for (index, position) in TabBarPosition.allCases.enumerated() {
            let item = menu.addItem(
                withTitle: position.title,
                action: #selector(changeTabBarPosition(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = index
            item.state = position == tabBarPosition ? .on : .off
        }
        return menu
    }

    @objc private func changeTabBarPosition(_ item: NSMenuItem) {
        guard TabBarPosition.allCases.indices.contains(item.tag) else { return }
        setTabBarPosition(TabBarPosition.allCases[item.tag])
    }

    @objc private func toggleAutoHideTabs() {
        setAutoHideTabs(!autoHideTabs)
    }

    func setAutoHideTabs(_ enabled: Bool) {
        guard autoHideTabs != enabled else { return }
        autoHideTabs = enabled
        tabBarHoverStart = nil
        tabBarLastTemporaryReveal = -.infinity
        workspace.setAutoHideTabBar(enabled)
        if !enabled { tabBarLastActive = 0 }
        syncIfVisible()
        onSessionChange?(self)
    }

    func setAutoHiddenTabBarRevealDelay(_ delay: TimeInterval) {
        guard delay.isFinite, TabBarRevealDelaySettings.delayRange.contains(delay) else {
            WindowAccess.logger.error("Invalid tab bar reveal delay: \(delay, privacy: .public)")
            return
        }
        autoHiddenTabBarRevealDelay = delay
    }

    private var canRevealAutoHiddenTabBar: Bool {
        autoHideTabs && !suspended && !quitting && picker == nil
            && window.isVisible && !window.isMiniaturized && window.isOnActiveSpace && !NSApp.isHidden
    }

    func updateAutoHiddenTabBar(
        at point: NSPoint, hoveringMenuBar: Bool = false, now: TimeInterval = ProcessInfo.processInfo.systemUptime
    )
    {
        guard canRevealAutoHiddenTabBar else {
            tabBarHoverStart = nil
            workspace.hideAutoHiddenToolbar()
            return
        }
        if isToolbarMenuOpen { return }
        if workspace.isAppTabChooserShown {
            tabBarLastActive = now
            return
        }
        if showsNumberedTabHints {
            tabBarLastActive = now
            workspace.setAutoHiddenToolbarVisible(true)
            return
        }
        if hoveringMenuBar || workspace.toolbarHoverFrame.contains(point) {
            if tabBarHoverStart == nil { tabBarHoverStart = now }
            tabBarLastActive = now
            if now - (tabBarHoverStart ?? now) >= autoHiddenTabBarRevealDelay {
                workspace.setAutoHiddenToolbarVisible(true)
            }
            return
        }
        tabBarHoverStart = nil
        if workspace.autoHiddenToolbarVisible,
           let panel = workspace.autoHiddenToolbarPanel,
           panel.frame.contains(point)
        {
            tabBarLastActive = now
            return
        }
        guard workspace.autoHiddenToolbarVisible else { return }
        guard now - tabBarLastActive >= (tabBarHideDelay ?? TabBarHideDelaySettings.defaultPointerDelay),
              now - tabBarLastTemporaryReveal >=
              (tabBarHideDelay ?? TabBarHideDelaySettings.defaultTemporaryRevealDelay)
        else { return }
        workspace.setAutoHiddenToolbarVisible(false)
    }

    func revealAutoHiddenTabBarTemporarily(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard canRevealAutoHiddenTabBar else { return }
        tabBarLastTemporaryReveal = now
        tabBarLastActive = now
        tabBarHoverStart = nil
        workspace.setAutoHiddenToolbarVisible(true)
    }

    func cycleTabs(_ offset: Int) {
        revealAutoHiddenTabBarTemporarily()
        session.cycle(offset)
    }

    /// The pane that a right-button gesture starting at `point` (AppKit screen coordinates) acts on, when
    /// `windowNumber`, the window the press reaches, is this workspace, its tab bar, or a window shown in a pane.
    func mouseGestureTarget(at point: NSPoint, over windowNumber: CGWindowID) -> MouseGestureTarget? {
        guard !suspended, !quitting, picker == nil, window.isVisible, !window.isMiniaturized else { return nil }
        let panes = workspace.gridAreas.map { window.convertToScreen($0.convert($0.bounds, to: nil)) }
        func target(_ cell: Int?) -> MouseGestureTarget {
            let pane = cell.flatMap { panes.indices.contains($0) ? panes[$0] : nil }
            return MouseGestureTarget(
                workspace: ObjectIdentifier(self),
                cell: cell,
                feedbackFrame: pane ?? window.frame
            )
        }
        if windowNumber == CGWindowID(window.windowNumber) {
            return target(panes.firstIndex { $0.contains(point) })
        }
        if let toolbar = toolbarPanelNumber, windowNumber == CGWindowID(toolbar) { return target(nil) }
        let cell = session.cells.firstIndex { id in
            id.flatMap { session.managedByID[$0] }
                .map { session.windowNumber(of: $0) == windowNumber } ?? false
        }
        return cell.map(target)
    }

    /// Performs a gesture's action on the pane it was made over, or the active pane over the tab bar. Layout and pin
    /// actions and pin toggles also target pinned panes. Application-wide actions go to the caller.
    func performMouseGesture(_ action: MouseGestureAction, cell: Int?) {
        guard !suspended, !quitting, picker == nil else { return }
        switch action {
        case .maximizeWorkspace: return maximizeWorkspace()
        case .minimizeWorkspace: return minimizeWorkspace()
        case .previousWorkspace, .nextWorkspace, .findWindow: return
        default: break
        }
        let actsOnPinnedPane = action == .splitPaneHorizontally || action == .splitPaneVertically
            || action == .unsplitPanes || action == .togglePanePin || action == .toggleTabPin
        if let cell, session.cells.indices.contains(cell), actsOnPinnedPane || !session.isPanePinned(cell) {
            session.activateCell(cell)
        }
        switch action {
        case .previousTab: cycleTabs(-1)
        case .nextTab: cycleTabs(1)
        case .previousUsedTab: selectPreviousUsedTab()
        case .newTab: newTab()
        case .previousPane: _ = activateAdjacentPane(-1)
        case .nextPane: _ = activateAdjacentPane(1)
        case .togglePanePin: session.setPanePinned(!session.isPanePinned(session.activeCell), at: session.activeCell)
        case .toggleTabPin:
            let tabID = session.activeGroupID ?? session.cells[session.activeCell]
            if let tabID { session.setTabPinned(!session.isTabPinned(tabID), for: tabID) }
        case .splitPaneHorizontally: splitPane(at: session.activeCell, axis: .horizontal)
        case .splitPaneVertically: splitPane(at: session.activeCell, axis: .vertical)
        case .unsplitPanes: session.setGrid(.single)
        case .releaseTab: removeSelected()
        case .addWindows:
            // The gesture kept its press from WindowDock, so the sheet would otherwise open in an inactive app.
            bringToFront()
            showPicker()
        case .previousWorkspace, .nextWorkspace, .findWindow, .maximizeWorkspace, .minimizeWorkspace: break
        }
    }

    func activateAdjacentPane(_ direction: Int) -> Bool {
        guard let id = session.activateAdjacentPane(direction) else { return false }
        revealAutoHiddenTabBarTemporarily()
        session.select(id, activate: true)
        return true
    }

    func sortTabsByApplicationName() {
        session.sortTabEntries { id in
            let ids = session.isPaneGroup(id) ? session.groupMembers(id) : [id]
            let names = ids.compactMap { session.managedByID[$0]?.candidate.application.localizedName }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            return names.isEmpty ? tabTitle(id) : names.joined(separator: " | ")
        }
    }

    func sortTabsByWindowTitle() {
        session.sortTabEntries(by: tabTitle)
    }

    @discardableResult
    func selectTab(at index: Int) -> Bool {
        let targets = session.numberedTabTargets
        guard targets.indices.contains(index) else { return false }
        revealAutoHiddenTabBarTemporarily()
        session.select(targets[index], activate: true)
        return true
    }

    func selectPreviousUsedTab() {
        guard session.canSelectPreviousUsedTab else { return }
        revealAutoHiddenTabBarTemporarily()
        session.selectPreviousUsedTab()
    }

    func menuWillOpen(_ menu: NSMenu) {
        // Only the top-level menu decides: a submenu can close while its parent stays open.
        guard menu.supermenu == nil else { return }
        isToolbarMenuOpen = true
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu.supermenu == nil else { return }
        isToolbarMenuOpen = false
        tabBarLastActive = ProcessInfo.processInfo.systemUptime
    }

    @objc private func selectTab(_ sender: NSButton) {
        guard tabEntries.indices.contains(sender.tag) else { return }
        workspace.dismissAppTabChooser()
        session.select(tabEntries[sender.tag], activate: true)
    }

    @objc private func removeTab(_ sender: NSButton) {
        guard tabEntries.indices.contains(sender.tag) else { return }
        session.remove(tabEntries[sender.tag])
    }

    var canCombinePanes: Bool { restorePrompt == nil && session.canCombineVisiblePanes }

    /// Turns the shown panes into one combined tab.
    func combinePanes() {
        guard canCombinePanes else { return }
        session.combineVisiblePanes()
    }

    func removeSelected() {
        if let id = session.selectedID { session.remove(id, closeWindow: false) }
    }

    func closeSelectedWindow() {
        if let id = session.selectedID { session.remove(id, closeWindow: true) }
    }

    @objc private func closeWorkspace() { requestClose() }

    func requestClose() { onClose?(self) }

    /// Moves the windows and automatically grouped apps of `others` into this workspace. The caller closes them.
    @discardableResult
    func absorbWorkspaces(_ others: [WorkspaceController]) -> Int {
        var moved = 0
        var bundleIDs = autoGroupBundleIDs
        for other in others where other !== self {
            other.cancelManagedWindowDrag()
            moved += session.absorbWindows(from: other.session)
            let added = other.autoGroupBundleIDs.filter { !bundleIDs.contains($0) }
            bundleIDs += added
        }
        autoGroupBundleIDs = bundleIDs
        return moved
    }

    /// Closes only the workspace UI; its managed windows must already have been restored or transferred.
    func finishClosing() {
        cancelTabPreview()
        quitting = true
        if let prompt = restorePrompt { finishRestore(prompt.id, choosing: []) }
        workspace.hideAutoHiddenToolbar()
        window.delegate = nil
        window.orderOut(nil)
        window.close()
    }

    private func scheduleEmptyWorkspaceDeletion() {
        // A restore prompt isn't a user-created tab. Skipping it must not delete the saved workspace.
        if tabIDs.contains(where: { $0 != restorePrompt?.id }) { hasContainedWindows = true }
        // A workspace on another desktop closes with its desktop's windows, or with the one it stands in for.
        guard deletesWhenEmpty, !isSpaceMember, hasContainedWindows, tabIDs.isEmpty, autoGroupBundleIDs.isEmpty,
              !quitting, picker == nil, !emptyDeletionScheduled
        else { return }
        emptyDeletionScheduled = true
        // A tab transfer still presents the destination and saves both workspaces after its source becomes empty.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.emptyDeletionScheduled = false
                guard self.deletesWhenEmpty, self.hasContainedWindows, self.tabIDs.isEmpty,
                      self.autoGroupBundleIDs.isEmpty, !self.quitting, self.picker == nil,
                      let onAutoDelete = self.onAutoDelete
                else { return }
                self.hasContainedWindows = false
                SavedLayout.remove(named: self.name)
                onAutoDelete(self)
                self.finishClosing()
            }
        }
    }

    @objc private func renameFromMenu() { onRename?(self) }

    @objc private func deleteFromMenu() { onDelete?(self) }

    @objc func minimizeWorkspace() { window.miniaturize(nil) }

    @objc func maximizeWorkspace() { window.toggleMaximize() }

    @objc func newTab() {
        guard !quitting, restorePrompt == nil, window.attachedSheet == nil else { return }
        session.newTab()
    }

    private func launchWindows(at url: URL, from page: UUID) async throws -> [WindowCandidate] {
        let windows = try await session.launchWindows(at: url, from: page)
        if let appID = windows.first?.application.bundleIdentifier { RecentApplications().record(appID) }
        return windows
    }

    var expandedWindowSearch: TabSearchPanel.ExpandedSearch {
        .init(access: session.access, isAvailable: { [weak self] candidate in
            guard let self, !quitting, !isRestoring else { return false }
            return !session.contains(candidate) && !session.isClaimedElsewhere(candidate)
        }, choose: { [weak self] candidate in
            guard let self, let page = destinationForSearchResult() else { return }
            _ = session.fillStartPage(page, with: [candidate])
        }, launch: { [weak self] url in
            guard let self, let page = destinationForSearchResult() else { return }
            Task { await self.openSearchResult(at: url, in: page) }
        })
    }

    private func openSearchResult(at url: URL, in page: UUID) async {
        do {
            let windows = try await launchWindows(at: url, from: page)
            guard !quitting else { return }
            if windows.isEmpty {
                showNotice(.attention(L("%@は起動しましたが、追加できるウィンドウが見つかりませんでした。", url.lastPathComponent)))
            } else {
                _ = session.fillStartPage(page, with: windows)
            }
        } catch is CancellationError {
            // Closing or leaving the destination tab cancels its launch.
        } catch {
            if !quitting {
                showNotice(.attention(L("%@を起動できませんでした: %@", url.lastPathComponent, error.localizedDescription)))
            }
        }
    }

    private func destinationForSearchResult() -> UUID? {
        guard !quitting, !isRestoring, window.attachedSheet == nil, ensureWindowAccess() else { return nil }
        if let id = session.selectedID, session.isStartPage(id), session.cellIndex(for: id) != nil { return id }
        let id = UUID()
        session.newTab(id: id)
        return id
    }

    // MARK: Automatic grouping

    /// Adds a window opened by a collected app. Unless `selecting`, it isn't selected: if the user is already working
    /// in the new window, the usual focus tracking shows its tab.
    @discardableResult
    func addAutomatically(_ candidate: WindowCandidate, selecting: Bool = false) throws -> Bool {
        guard acceptsAutomaticWindows, let id = try session.addInBackground(candidate) else { return false }
        if selecting {
            revealTabBarOnSelectionChange { session.select(id, activate: true) }
        } else {
            focusedWindowChanged(for: candidate.application.processIdentifier)
        }
        return true
    }

    private func autoGroupMenuItems(forTab tab: Int) -> [NSMenuItem] {
        guard tabEntries.indices.contains(tab), !session.isPaneGroup(tabEntries[tab]) else { return [] }
        let available = autoGrouping != nil && restorePrompt == nil
        var items: [NSMenuItem] = []
        if let application = session.managedByID[tabEntries[tab]]?.candidate.application {
            let toggle = NSMenuItem(
                title: L("「%@」の新しいウィンドウを自動でこのワークスペースに追加", application.localizedName ?? L("対象アプリ")),
                action: nil, keyEquivalent: ""
            )
            if let bundleID = autoGrouping?.bundleIdentifier(application) ?? application.bundleIdentifier {
                toggle.state = autoGroupBundleIDs.contains(bundleID) ? .on : .off
                if available {
                    toggle.action = #selector(toggleAutoGroupFromMenu(_:))
                    toggle.target = self
                    toggle.representedObject = bundleID
                }
            } else {
                toggle.toolTip = L("このアプリは識別できないため、新しいウィンドウを自動で追加できません。")
            }
            items.append(toggle)
        }
        let choose = NSMenuItem(
            title: items.isEmpty ? L("新しいウィンドウを自動で追加するアプリを選ぶ…") : L("別のアプリを選ぶ…"),
            action: available ? #selector(chooseAutoGroupApplications) : nil, keyEquivalent: ""
        )
        choose.target = self
        items.append(choose)
        return items
    }

    var canChooseAutoGroupApplications: Bool {
        autoGrouping != nil && restorePrompt == nil && !quitting && !isRestoring
    }

    @objc private func toggleAutoGroupFromMenu(_ item: NSMenuItem) {
        guard let bundleID = item.representedObject as? String, let autoGrouping else { return }
        if autoGroupBundleIDs.contains(bundleID) {
            autoGrouping.unregister(bundleID, from: self)
        } else {
            autoGrouping.register([bundleID], in: self)
        }
    }

    @objc func chooseAutoGroupApplications() {
        guard canChooseAutoGroupApplications else { return }
        autoGrouping?.chooseApplications(for: self)
    }

    func collectRestoration(
        _ saved: SavedWorkspace,
        excluding: [WindowCandidate],
        automaticallyRestore: Bool = false,
        completion: @escaping ([WindowCandidate]) -> Void
    ) {
        guard !quitting, restorePrompt == nil, picker == nil else { return completion([]) }
        guard ensureWindowAccess() else {
            guard automaticallyRestore else { return completion([]) }
            let prompt = RestorePrompt(workspace: saved, excluding: excluding, completion: completion)
            restorePrompt = prompt
            session.newTab(id: prompt.id)
            return
        }
        if automaticallyRestore {
            let scan = session.access.scan()
            if !scan.failureNote.isEmpty { showNotice(.attention(scan.failureNote)) }
            let available = scan.windows.filter { candidate in
                !session.contains(candidate) && !session.isClaimedElsewhere(candidate)
                    && !excluding.contains { $0.isSameWindow(as: candidate) }
            }
            let matches = SavedLayout.suggest(saved.windows, among: available, frameOf: session.access.frame)
                .map { available[$0] }
            DispatchQueue.main.async { completion(matches) }
            return
        }
        let prompt = RestorePrompt(workspace: saved, excluding: excluding, completion: completion)
        restorePrompt = prompt
        session.newTab(id: prompt.id)
    }

    @discardableResult
    private func finishRestore(_ id: UUID, choosing candidates: [WindowCandidate]) -> Bool {
        guard let prompt = restorePrompt, prompt.id == id else { return false }
        restorePrompt = nil
        if session.isStartPage(id) { session.remove(id, closeWindow: false) }
        // Let removal/closing finish before presenting the next workspace or registering any AX windows.
        DispatchQueue.main.async { prompt.completion(candidates) }
        return true
    }

    private func ensureWindowAccess() -> Bool {
        guard !session.access.isTrusted() else { return true }
        session.access.requestPermission()
        showNotice(.attention(L("システム設定 → プライバシーとセキュリティ → アクセシビリティで WindowDock を許可し、もう一度追加してください。")))
        return false
    }

    @objc func showPicker() {
        guard !quitting, picker == nil, restorePrompt == nil, ensureWindowAccess() else { return }
        let scan = session.access.scan()
        let candidates = scan.windows.filter { candidate in
            !session.contains(candidate) && !(isRegisteredElsewhere?(candidate) ?? false)
        }
        var selected: [WindowCandidate]?
        picker = WindowPicker(candidates: candidates, failedApplications: scan.failedApplications) { selected = $0 }
        picker?.present(on: window) { [weak self] in
            self?.picker = nil
            // Add before checking emptiness, but only after the sheet has left the screen.
            if let selected { self?.session.add(selected) }
            self?.scheduleSelectedWindowRaise(activate: true)
            self?.scheduleEmptyWorkspaceDeletion()
        }
    }

    @objc private func openPermission() {
        WindowAccess.requestPermission()
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        if !NSWorkspace.shared.open(url) {
            showNotice(.attention(L("システム設定を開けませんでした。アクセシビリティ設定を手動で開いてください。")))
        }
    }

    /// Whether a view under a click (window-server coordinates) acts on the click itself, such as a tab,
    /// a toolbar control or a pane, instead of leaving the workspace in front of its windows.
    func handlesActivatingClick(at point: CGPoint) -> Bool {
        guard let screen = NSScreen.screens.first, let frameView = window.contentView?.superview else { return false }
        let location = window.convertPoint(fromScreen: NSPoint(x: point.x, y: screen.frame.maxY - point.y))
        return Self.handlesClick(in: frameView, at: location)
    }

    private static func handlesClick(in frameView: NSView, at location: NSPoint) -> Bool {
        var view = frameView.hitTest(location)
        while let current = view {
            if current is NSControl || current is NSScrollView || current.acceptsFirstMouse(for: nil) { return true }
            view = current.superview
        }
        return false
    }

    /// The auto-hidden tab bar is a non-activating panel, so WindowDock does not activate on its own when it is
    /// clicked. Activate this workspace and keep WindowDock active, so that its menu bar stays; a tab hands focus to
    /// its window, and moving the workspace by the bar hands it back once released.
    private func activateFromAutoHiddenToolbar(_ event: NSEvent) {
        guard !NSApp.isActive || !window.isKeyWindow,
              !suspended, !quitting, !window.isMiniaturized, picker == nil
        else { return }
        if !NSApp.isActive {
            toolbarActivationRequest = ProcessInfo.processInfo.systemUptime
            // A click raises only the clicked window; activating normally would raise every workspace.
            window.orderFrontRegardless()
            if !WindowAccess.activateFrontWindowOnly(ProcessInfo.processInfo.processIdentifier) {
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        window.makeKey()
        scheduleSelectedWindowRaise()
    }

    private var toolbarActivationRequest: TimeInterval?

    /// Whether a click on the auto-hidden tab bar has just asked WindowDock to activate. Activation restores
    /// the previous key window, so the caller makes this workspace key again.
    func claimToolbarActivation() -> Bool {
        defer { toolbarActivationRequest = nil }
        return toolbarActivationRequest.map { ProcessInfo.processInfo.systemUptime - $0 < 2 } ?? false
    }

    func bringToFront() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Brings the workspace and then its windows to the front without waiting for WindowDock to be active,
    /// such as while a tab is dragged over it.
    func reveal() {
        guard acceptsWindowDrag, window.attachedSheet == nil else { return }
        window.orderFrontRegardless()
        session.raiseSelected(activate: true)
    }

    /// Makes this the workspace that comes back when WindowDock is activated again. Activating WindowDock now would
    /// bring every workspace forward, and while it is still active, the raise that becoming key schedules could
    /// order the frame above windows that `reveal()` has just handed focus to.
    func makeKeyAfterReveal() {
        window.makeKey()
        windowRaisePending = false
    }

    private struct TabSendRequest {
        let id: UUID
        weak var destination: WorkspaceController?
        let createsWorkspace: Bool
    }

    /// "Move to Another Workspace" for a window tab: the other workspaces, then a new one.
    private func sendTabMenuItem(forTab tab: Int) -> NSMenuItem? {
        guard let destinations = tabSendDestinations?(), tabEntries.indices.contains(tab),
              session.managedByID[tabEntries[tab]] != nil
        else { return nil }
        let id = tabEntries[tab]
        let available = acceptsWindowDrag
        let submenu = NSMenu()
        func add(_ title: String, _ destination: WorkspaceController?, enabled: Bool) {
            let item = submenu.addItem(
                withTitle: title, action: enabled ? #selector(sendTabFromMenu(_:)) : nil, keyEquivalent: ""
            )
            item.target = self
            item.representedObject = TabSendRequest(
                id: id, destination: destination, createsWorkspace: destination == nil
            )
        }
        for destination in destinations {
            add(destination.name, destination, enabled: available && destination.acceptsWindowDrag)
        }
        if !destinations.isEmpty { submenu.addItem(.separator()) }
        add(L("新規ワークスペース"), nil, enabled: available)
        let item = NSMenuItem(title: L("別のワークスペースへ移動"), action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    @objc private func sendTabFromMenu(_ item: NSMenuItem) {
        guard let request = item.representedObject as? TabSendRequest, session.tabIDs.contains(request.id),
              request.createsWorkspace || request.destination != nil
        else { return }
        onSendTab?(request.id, request.destination)
    }

    // MARK: Shortcuts and drag and drop

    var visiblePIDs: Set<pid_t> {
        Set(session.visibleWindows.map { $0.candidate.application.processIdentifier })
    }

    var canHandleShortcut: Bool {
        !tabIDs.isEmpty && picker == nil && window.attachedSheet == nil && !suspended && !window
            .isMiniaturized && !NSApp.isHidden
            && !quitting
    }

    var acceptsWindowDrag: Bool {
        restorePrompt == nil && picker == nil && !suspended && !quitting && window.isVisible
            && window.isOnActiveSpace && !window.isMiniaturized && !NSApp.isHidden
    }

    /// Whether `number` is one of the windows that take drops for this workspace.
    func isWindowDropTarget(_ number: CGWindowID) -> Bool {
        [window.windowNumber, toolbarPanelNumber ?? 0].contains { $0 > 0 && CGWindowID($0) == number }
    }

    /// The panel showing where a dragged window will be added, if shown.
    var windowDropPanelNumbers: [Int] {
        workspace.windowDropPanel.map(\.windowNumber).flatMap { $0 > 0 ? [$0] : nil } ?? []
    }
    var toolbarPanelNumber: Int? { workspace.toolbarPanelWindowNumber }
    var autoHideHoverFrame: NSRect { workspace.toolbarHoverFrame }
    var isAutoHiddenToolbarVisible: Bool { workspace.autoHiddenToolbarVisible }

    func hideTabTransferTargets() {
        workspace.hideExternalTabTargets()
        workspace.hideWindowDropTarget()
    }
    func endTabTransferDrag() { workspace.endTabDrag() }
    func tabRowContains(_ point: NSPoint) -> Bool { workspace.tabRowContains(point) }
    func previewTabTransfer(pasteboard: NSPasteboard, source: NSButton, at point: NSPoint) {
        _ = workspace.updateFloatingTab(pasteboard: pasteboard, source: source, screenPoint: point)
    }
    func completeTabDrop(pasteboard: NSPasteboard, source: NSButton, at point: NSPoint) -> Bool {
        workspace.completeTabDrop(pasteboard: pasteboard, source: source, screenPoint: point)
    }

    func showWindowDropTarget(at point: NSPoint, application: NSRunningApplication?, title: String?) {
        guard acceptsWindowDrag else { return hideWindowDropTarget() }
        workspace.showWindowDropTarget(
            at: point, requiresPermission: !WindowAccess.isTrusted, application: application, title: title
        )
    }

    func hideWindowDropTarget() { workspace.hideWindowDropTarget() }

    func windowDropInsertionIndex(at point: NSPoint) -> Int {
        session.tabIndex(forEntryAt: workspace.tabInsertionIndex(at: point))
    }

    func acceptsWindowDrop(at point: NSPoint) -> Bool {
        acceptsWindowDrag && workspace.acceptsWindowDrop(at: point)
    }

    func finishWindowDrag(_ drag: WorkspaceWindowDrag, accessibilityPoint: CGPoint, insertionIndex: Int) {
        guard WindowAccess.isTrusted else {
            WindowAccess.requestPermission()
            showNotice(.attention(L("追加にはアクセシビリティ権限が必要です。システム設定で現在の WindowDock を許可してください。")))
            return
        }
        do {
            let candidate = try WindowAccess.candidate(matching: drag.window)
            let actual = try WindowAccess.frame(candidate.element)
            guard drag.canDrop(at: accessibilityPoint, actualFrame: actual, acceptsPoint: true) else {
                showNotice(.attention(L("ウィンドウの位置・サイズが変わったため追加できませんでした。もう一度移動して離してください。")))
                return
            }
            if let registered = session.windows.first(where: { $0.candidate.isSameWindow(as: candidate) }) {
                session.select(registered.id)
                showNotice(.information(L("このウィンドウは既に登録されています。")))
            } else if isRegisteredElsewhere?(candidate) == true {
                showNotice(.information(L("このウィンドウは別のワークスペースに登録されています。")))
            } else {
                session.add(
                    candidate, originalFrame: drag.originalFrame, at: insertionIndex
                )
            }
        } catch {
            WindowAccess.logger.error("\(error.localizedDescription, privacy: .public)")
            showNotice(.attention(error.localizedDescription))
        }
    }

    // MARK: Window state

    func windowDidMove(_ notification: Notification) {
        workspace.updateToolbarPanelFrame()
        hideTabOverview()
        if !window.isApplyingWorkspaceFrame { syncIfVisible() }
        scheduleSettledSync()
    }

    func windowDidResize(_ notification: Notification) {
        workspace.updateToolbarPanelFrame()
        hideTabOverview()
        if !window.isApplyingWorkspaceFrame { syncIfVisible() }
        scheduleSettledSync()
    }

    /// Zooming animates the workspace's frame; its windows catch up with it afterwards.
    func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool {
        extendWorkspaceFrameSettling()
        return true
    }

    /// The window server can resize the workspace from just outside its edges.
    func windowDidEndLiveResize(_ notification: Notification) {
        extendWorkspaceFrameSettling()
        scheduleSettledSync()
    }

    private var settledSyncGeneration = 0

    /// Zoom animates the frame, and target apps resize asynchronously; realign once everything has settled
    /// so the managed window fully covers its pane instead of leaving the opaque pane exposed.
    private func scheduleSettledSync() {
        guard managedWindowDrag == nil else { return }
        settledSyncGeneration += 1
        let generation = settledSyncGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, generation == self.settledSyncGeneration,
                  !self.suspended, self.picker == nil, !self.quitting, !self.window.isMiniaturized
            else { return }
            self.workspace.refreshCoverage()
            self.session.realign()
        }
    }

    func syncIfVisible(showShortcutHint: Bool = true) {
        guard !suspended, picker == nil, !quitting else { return }
        workspace.refreshCoverage()
        syncManagedWindows(showShortcutHint: showShortcutHint)
    }

    /// Leaves out the window the user is moving or resizing; setting its frame would fight the user or its app.
    private func syncManagedWindows(showShortcutHint: Bool = true) {
        if workspaceFrameInteractionActive || window.inLiveResize {
            let id = managedWindowDrag?.id ?? settlingManagedWindowID ?? zoomLeaderID.flatMap {
                isSettlingWorkspaceFrame ? $0 : nil
            }
            session.syncDuringWorkspaceFrameInteraction(showShortcutHint: showShortcutHint, excluding: id)
            return
        }
        if let id = managedWindowDrag?.id ?? settlingManagedWindowID ?? zoomLeaderID {
            session.sync(excluding: id, showShortcutHint: showShortcutHint)
        } else {
            session.sync(showShortcutHint: showShortcutHint)
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        scheduleSelectedWindowRaise()
    }

    func windowDidResignKey(_ notification: Notification) {
        // Another window became key first; a later handoff would steal its focus.
        windowRaisePending = false
        windowFocusRequest = nil
    }

    func scheduleSelectedWindowRaiseIfPending() {
        if windowRaisePending { scheduleSelectedWindowRaise() }
    }

    /// Brings the workspace forward and then its windows above it, handing focus to the selected window.
    func present() {
        if window.holdsOrderedOut {
            // None of the workspace's windows are on its own desktop; go to the selected tab's window instead.
            let selected = session.selectedTabEntry.flatMap { session.windowsOnOtherSpaces.contains($0) ? $0 : nil }
            if let id = selected ?? session.windows.first?.id { session.select(id, activate: true) }
            return
        }
        bringToFront()
        scheduleSelectedWindowRaise(activate: true)
    }

    func scheduleSelectedWindowRaise(activate: Bool = false) {
        windowRaisePending = true
        if activate { windowFocusRequest = ProcessInfo.processInfo.systemUptime }
        guard !windowRaiseScheduled else { return }
        windowRaiseScheduled = true
        // Do not change window ordering during button tracking or window dragging.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated { self?.raiseSelectedWindowIfReady() }
        }
    }

    private func raiseSelectedWindowIfReady() {
        windowRaiseScheduled = false
        // The mouse-up monitor retries once the button is released.
        guard windowRaisePending, NSEvent.pressedMouseButtons == 0 else { return }
        guard !suspended, !quitting, !window.isMiniaturized, picker == nil, window.attachedSheet == nil else {
            windowRaisePending = false
            windowFocusRequest = nil
            return
        }
        // A click on an inactive workspace can be handled before the app's activation arrives. Keep the request
        // until the app is active and this window is key, which schedules it again.
        guard NSApp.isActive, window.isKeyWindow else { return }
        let activate = windowFocusRequest.map { ProcessInfo.processInfo.systemUptime - $0 < 2 } ?? false
        windowRaisePending = false
        windowFocusRequest = nil
        // Order the frame first so that the windows end up above it.
        window.orderFront(nil)
        fullScreenExitTimer?.invalidate()
        fullScreenExitTimer = nil
        // Focusing a full-screen window would switch to its Space instead of showing it in its pane.
        if returnsFullScreenWindows, session.leaveFullScreen() {
            refitAfterLeavingFullScreen(raiseWindows: true, activate: activate)
            return
        }
        session.refitDisplacedWindows()
        session.raiseSelected(activate: activate)
    }

    private var fullScreenExitTimer: Timer?

    private func refitAfterLeavingFullScreen(raiseWindows: Bool, activate: Bool = false) {
        let start = ProcessInfo.processInfo.systemUptime
        var lastRequest = start
        fullScreenExitTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, !self.suspended, !self.quitting, !self.window.isMiniaturized, self.picker == nil,
                      self.returnsFullScreenWindows,
                      raiseWindows || self.returnsDisplacedWindows
                else {
                    return timer.invalidate()
                }
                guard NSEvent.pressedMouseButtons == 0 else { return }
                guard !self.session.hasFullScreenWindow else {
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - start > 5 {
                        timer.invalidate()
                        WindowAccess.logger.error("Timed out waiting for a managed window to leave full screen")
                    } else if now - lastRequest >= 1 {
                        // A window still entering full screen ignores the request to leave it.
                        lastRequest = now
                        _ = self.session.leaveFullScreen()
                    }
                    return
                }
                timer.invalidate()
                self.fullScreenExitTimer = nil
                self.session.refitDisplacedWindows()
                guard raiseWindows, NSApp.isActive, self.window.isKeyWindow else { return }
                self.window.orderFront(nil)
                self.session.raiseSelected(activate: activate)
            }
        }
    }

    var onSuspend: (() -> Void)?

    func windowWillMiniaturize(_ notification: Notification) {
        cancelTabPreview()
        onSuspend?()
        suspended = true
        workspace.hideAutoHiddenToolbar()
        session.suspend()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        suspended = false
        session.resume()
        scheduleSelectedWindowRaise(activate: true)
    }

    func applicationDidHide() {
        cancelTabPreview()
        onSuspend?()
        suspended = true
        workspace.hideAutoHiddenToolbar()
        session.suspend()
    }

    func applicationDidUnhide() {
        suspended = false
        if !window.isMiniaturized {
            session.resume()
            refreshSpaceWorkspaces(force: true)
            scheduleSelectedWindowRaise()
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        requestClose()
        return false
    }
}
