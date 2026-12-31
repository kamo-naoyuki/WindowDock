import AppKit
import ServiceManagement
import Sparkle
import WindowDockCore

@main
enum WindowDockApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum StartupRestoreBehavior: String, CaseIterable {
        case ask
        case automatic
        case never

        var title: String {
            switch self {
            case .ask: "毎回確認する"
            case .automatic: "前回のウィンドウに一致するものを自動で復元する"
            case .never: "復元しない"
            }
        }
    }

    private var sessionInactive = false
    private static var isScreenUnavailable: Bool {
        guard let info = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return (info["CGSSessionScreenIsLocked"] as? Bool) == true || (info["kCGSessionOnConsoleKey"] as? Bool) == false
    }
    private var pruneResumeDate = Date.distantPast

    private static let updatePolicy = LocalBuildUpdatePolicy()
    private let updater = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: AppDelegate.updatePolicy, userDriverDelegate: nil
    )
    private weak var automaticallyDownloadsUpdatesMenuItem: NSMenuItem?
    private weak var launchAtLoginMenuItem: NSMenuItem?
    private var startupRestoreBehavior: StartupRestoreBehavior {
        guard let rawValue = UserDefaults.standard.string(forKey: "startupRestoreBehavior"),
              let behavior = StartupRestoreBehavior(rawValue: rawValue)
        else { return .ask }
        return behavior
    }
    /// The workspaces the user opened, which are listed, saved and restored.
    private var controllers: [WorkspaceController] = []
    /// The opened workspaces with the ones standing in for them on other desktops.
    private var allControllers: [WorkspaceController] { controllers.flatMap(\.spaceGroup.workspaces) }
    private var workspaceCounter = 0
    private var skipLayoutSave = false
    private var workspaceMenu: NSMenu!
    private var timer: Timer?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var quitting = false
    private var monitorTrust: Bool?
    private var tabMenu: NSMenu!
    private var viewMenu: NSMenu!
    private var settingsMenu: NSMenu!
    private var tabSearchPanel: TabSearchPanel?
    private var shortcutContext = WorkspaceShortcutContext()
    private var shortcutConfiguration = KeyboardShortcutConfiguration.defaults
    private var shortcutSettingsWindow: KeyboardShortcutSettingsWindow?
    private var mouseGestureConfiguration = MouseGestureConfiguration.defaults
    private var mouseGestureSettingsWindow: MouseGestureSettingsWindow?
    private let tabOutsideDropSettings = TabOutsideDropSettings()
    private let tabBarHideDelaySettings = TabBarHideDelaySettings()
    private let tabBarRevealDelaySettings = TabBarRevealDelaySettings()
    private let verticalTabBarWidthSettings = VerticalTabBarWidthSettings()
    private let paneDividerWidthSettings = PaneDividerWidthSettings()
    private let tabPreviewSettings = TabPreviewSettings()
    private let tabHoverSwitchDelaySettings = TabHoverSwitchDelaySettings()
    private let newWorkspaceTabBarPositionSettings = NewWorkspaceTabBarPositionSettings()
    private let newTabInsertionSettings = NewTabInsertionSettings()
    private let tabAppColorStyleSettings = TabAppColorStyleSettings()
    private let applicationLanguageSettings = ApplicationLanguageSettings()
    private var newWorkspaceTabBarPositionMenu: NSMenu?
    private var newTabInsertionPositionMenu: NSMenu?
    private var applicationLanguageMenu: NSMenu?
    private lazy var tabBarOpacitySettings: TabBarOpacitySettings = {
        let settings = TabBarOpacitySettings()
        settings.onChange = { [weak self] opacity in
            for controller in self?.allControllers ?? [] { controller.setTabBarOpacity(opacity) }
        }
        return settings
    }()
    private lazy var underlaidTabIconOpacitySettings: UnderlaidTabIconOpacitySettings = {
        let settings = UnderlaidTabIconOpacitySettings()
        settings.onChange = { [weak self] opacity in
            for controller in self?.allControllers ?? [] { controller.setUnderlaidTabIconOpacity(opacity) }
        }
        return settings
    }()
    private var dragTimer: Timer?
    private var leftMousePress = LeftMousePress()
    private let managedWindowPress = ManagedWindowPress()
    private let managedWindowFollowInput = ManagedWindowFollowInput()
    private lazy var tabTransfer: WorkspaceTabTransfer = {
        let transfer = WorkspaceTabTransfer { [weak self] in self?.allControllers ?? [] }
        transfer.onBegin = { [weak self] in self?.cancelWindowDrag() }
        transfer.onTransfer = { [weak self] source, destination in
            guard let self else { return }
            SavedLayout.upsert([
                self.savedWorkspace(self.primary(of: source)),
                self.savedWorkspace(self.primary(of: destination))
            ])
        }
        transfer.outsideDropAction = { [weak self] in self?.tabOutsideDropSettings.action ?? .release }
        transfer.createWorkspace = { [weak self] point in self?.addWorkspace(dropPoint: point) }
        transfer.discardWorkspace = { [weak self] controller in
            self?.controllers.removeAll { $0 === controller }
            controller.finishClosing()
            self?.autoGrouping.refresh()
        }
        transfer.onRelease = { [weak self] source in
            guard let self else { return }
            SavedLayout.upsert([self.savedWorkspace(self.primary(of: source))])
        }
        return transfer
    }()
    private let releaseNotes = ReleaseNotesPresenter()
    private let paneDividerRightClick = PaneDividerRightClick()
    private lazy var mouseGestures: MouseGestureMonitor = {
        let monitor = MouseGestureMonitor { [weak self] in self?.allControllers ?? [] }
        // A gesture keeps its right press from every application, including WindowDock's own monitors.
        monitor.onGesture = { [weak self] in
            guard let self else { return }
            self.leftMousePress.cancel()
            self.shortcutContext.reset()
            self.cancelWindowDrag()
            self.allControllers.forEach { $0.cancelManagedWindowDrag() }
        }
        monitor.onFailure = { [weak self] in
            self?.activeController?.showNotice(.attention(L("マウスジェスチャーを開始できませんでした。アクセシビリティ権限を確認してください。")))
        }
        monitor.performApplicationAction = { [weak self] action, controller in
            guard let self else { return }
            switch action {
            case .previousWorkspace: self.activation.cycle(-1)
            case .nextWorkspace: self.activation.cycle(1)
            case .findWindow:
                guard controller.window.attachedSheet == nil else { return }
                controller.bringToFront()
                self.showWindowSearch(over: controller)
            default: break
            }
        }
        return monitor
    }()
    private lazy var activation = WorkspaceActivation { [weak self] in self?.allControllers ?? [] }
    private lazy var autoGrouping: AutoGroupCoordinator = {
        let coordinator = AutoGroupCoordinator { [weak self] in self?.controllers ?? [] }
        coordinator.save = { [weak self] in self?.persist($0) }
        coordinator.selectsAddedWindows = isSettingEnabled(.selectAutomaticallyAddedTabs)
        return coordinator
    }()
    private lazy var windowDrop: WorkspaceWindowDrop = {
        let drop = WorkspaceWindowDrop { [weak self] in self?.allControllers ?? [] }
        drop.isEnabled = isSettingEnabled(.addWindowsByDragging)
        drop.onSamplingFailure = { [weak self] error in
            self?.activeController?.showNotice(.attention(error.localizedDescription))
        }
        return drop
    }()

    private var activeController: WorkspaceController? { activation.activeController }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: [
            Setting.closeOnRelease.rawValue: false,
            "controlTabSwitching": true,
            Setting.addWindowsByDragging.rawValue: true,
            Setting.autoHideNewWorkspaces.rawValue: false,
            Setting.revealTabBarFromMenuBar.rawValue: true,
            Setting.wrapCrowdedTabs.rawValue: false,
            Setting.showTabIconsOnly.rawValue: false,
            Setting.underlayTabIcons.rawValue: false,
            Setting.hideTabIcons.rawValue: false,
            Setting.colorTabsByApp.rawValue: false,
            Setting.showTabPanda.rawValue: false,
            Setting.shortenCommonTabPrefixes.rawValue: true,
            Setting.keepSameAppTabsTogether.rawValue: false,
            Setting.showCloseButtonOnActiveTab.rawValue: false,
            Setting.compactTabBar.rawValue: false,
            Setting.switchTabsOnHover.rawValue: false,
            Setting.switchTabsOnScroll.rawValue: true,
            Setting.tabHoverPreview.rawValue: true,
            Setting.expandedWindowSearch.rawValue: false,
            Setting.snapWorkspaceToEdges.rawValue: true,
            Setting.equalizePanesOnDividerDoubleClick.rawValue: true,
            Setting.snapPaneDividersToRatios.rawValue: false,
            Setting.showTabAudioIndicators.rawValue: true,
            Setting.returnFullScreenWindows.rawValue: false,
            Setting.deleteEmptyWorkspaces.rawValue: false,
            Setting.selectAutomaticallyAddedTabs.rawValue: true,
            Setting.showReleaseNotesAfterUpdate.rawValue: true,
            "startupRestoreBehavior": StartupRestoreBehavior.ask.rawValue,
        ])
        loadShortcutConfiguration()
        loadMouseGestureConfiguration()
        releaseNotes.applicationLaunched(
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            isLocalBuild: Bundle.main.object(forInfoDictionaryKey: LocalBuildUpdatePolicy.infoKey) as? Bool == true,
            isEnabled: isSettingEnabled(.showReleaseNotesAfterUpdate)
        )
        buildMenu()
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [
            .keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp,
        ]) { [weak self] event in
            if event.type == .flagsChanged {
                self?.updateNumberedTabHints(for: event.modifierFlags)
                return event
            }
            if event.type == .keyDown,
               ShortcutRecorderField.capture(event, firstResponder: NSApp.keyWindow?.firstResponder) {
                return nil
            }
            if event.type == .keyDown, self?.shortcutSettingsWindow?.handleStandardClose(event) == true
                || self?.mouseGestureSettingsWindow?.handleStandardClose(event) == true
                || self?.releaseNotes.handleStandardClose(event) == true
            {
                return nil
            }
            if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) {
                self?.shortcutContext.reset()
                self?.cancelWindowDrag()
                if event.type == .leftMouseDown {
                    self?.beginLeftMousePress(reachedWindowDock: true)
                } else {
                    self?.leftMousePress.cancel()
                    self?.allControllers.forEach { $0.cancelManagedWindowDrag() }
                }
                return event
            }
            if event.type == .leftMouseUp {
                self?.finishLeftMousePress()
                self?.allControllers.forEach { $0.scheduleSelectedWindowRaiseIfPending() }
                return event
            }
            if self?.handleShortcut(event) == true { return nil }
            return event
        }
        refreshGlobalMonitor()
        mouseGestures.configuration = mouseGestureConfiguration
        startWindowDragMonitoring()
        NotificationCenter.default.addObserver(
            self, selector: #selector(workspaceKeyWindowChanged(_:)), name: NSWindow.didBecomeKeyNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(frontApplicationChanged(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil
        )
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated {
                self?.sessionInactive = true
            }
        }
        center.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated {
                self?.sessionInactive = false
                self?.pruneResumeDate = Date().addingTimeInterval(5)
                // Global event monitors can stop delivering events across a session switch.
                self?.refreshGlobalMonitor(force: true)
            }
        }
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated {
                self?.sessionInactive = true
            }
        }
        distributed.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated {
                self?.sessionInactive = false
                self?.pruneResumeDate = Date().addingTimeInterval(5)
                // Global event monitors can stop delivering events across a session switch.
                self?.refreshGlobalMonitor(force: true)
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshGlobalMonitor()
                // While the login window / another user is in front, AX queries fail; don't mistake that for closed windows.
                guard let self, !self.tabTransfer.isActive, !self.sessionInactive,
                      !Self.isScreenUnavailable, Date() >= self.pruneResumeDate
                else { return }
                self.allControllers.forEach { $0.session.pruneClosedWindows() }
                self.autoGrouping.poll()
                // Don't cover the question of which windows to restore.
                if !self.allControllers.contains(where: \.isRestoring) { self.releaseNotes.showPending() }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        let layouts = SavedLayout.load().filter { !$0.windows.isEmpty || !($0.autoGroupBundleIDs ?? []).isEmpty }
        let restoreBehavior = startupRestoreBehavior
        let saved: [SavedWorkspace]
        switch restoreBehavior {
        case .ask: saved = chooseWorkspacesToRestore(layouts)
        case .automatic: saved = layouts
        case .never: saved = []
        }
        WorkspaceRestore.start(saved, automaticallyRestore: restoreBehavior == .automatic) {
            self.addWorkspace(name: $0)
        }
        autoGrouping.start()
    }

    private func summary(of workspace: SavedWorkspace) -> String {
        var summary = "\(workspace.name) — " + L("%d個のウィンドウ", workspace.windows.count)
        if let rules = workspace.autoGroupBundleIDs, !rules.isEmpty {
            summary += L("、新しいウィンドウを自動で追加するアプリ%d個", rules.count)
        }
        return summary
    }

    /// Lets the user pick which saved workspaces to bring back; a single workspace needs no question.
    private func chooseWorkspacesToRestore(_ workspaces: [SavedWorkspace]) -> [SavedWorkspace] {
        guard workspaces.count > 1 else { return workspaces }
        let checks = workspaces.map { workspace -> NSButton in
            let check = NSButton(checkboxWithTitle: summary(of: workspace), target: nil, action: nil)
            check.state = .on
            return check
        }
        let list = NSStackView(views: checks)
        list.orientation = .vertical
        list.alignment = .leading
        list.frame = NSRect(origin: .zero, size: list.fittingSize)
        let alert = NSAlert()
        alert.messageText = L("前回のワークスペースを復元")
        alert.informativeText = L("復元するワークスペースを選んでください。")
        alert.accessoryView = list
        alert.addButton(withTitle: L("復元"))
        alert.addButton(withTitle: L("復元しない"))
        guard alert.runModal() == .alertFirstButtonReturn else { return [] }
        return zip(workspaces, checks).filter { $0.1.state == .on }.map { $0.0 }
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let active = activeController.map(primary(of:))
        for controller in controllers {
            let item = NSMenuItem(title: controller.name, action: #selector(showWorkspace(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = controller
            item.state = controller === active ? .on : .off
            menu.addItem(item)
        }
        appendClosedWorkspaces(to: menu)
        menu.addItem(.separator())
        let new = NSMenuItem(title: L("新規ワークスペース"), action: #selector(newWorkspace), keyEquivalent: "")
        new.target = self
        menu.addItem(new)
        return menu
    }

    // MARK: Menu

    private enum Setting: String {
        case closeOnRelease = "closeWindowsOnTabRelease"
        case addWindowsByDragging = "addWindowsByDragging"
        case autoHideNewWorkspaces = "autoHideNewWorkspaces"
        case revealTabBarFromMenuBar
        case wrapCrowdedTabs
        case showTabIconsOnly
        case underlayTabIcons
        case hideTabIcons
        case groupTabsByApp
        case colorTabsByApp
        case showTabPanda
        case shortenCommonTabPrefixes
        case keepSameAppTabsTogether
        case showCloseButtonOnActiveTab
        case compactTabBar
        case switchTabsOnHover
        case switchTabsOnScroll
        case tabHoverPreview
        case expandedWindowSearch
        case snapWorkspaceToEdges
        case equalizePanesOnDividerDoubleClick
        case snapPaneDividersToRatios
        case showTabAudioIndicators
        case returnFullScreenWindows = "returnFullScreenWindowsToPanes"
        case deleteEmptyWorkspaces = "deleteEmptyWorkspaces"
        case selectAutomaticallyAddedTabs
        case showReleaseNotesAfterUpdate

        var defaultValue: Bool {
            switch self {
            case .closeOnRelease, .autoHideNewWorkspaces, .returnFullScreenWindows, .deleteEmptyWorkspaces,
                 .wrapCrowdedTabs, .showTabIconsOnly, .underlayTabIcons, .hideTabIcons, .groupTabsByApp,
                 .colorTabsByApp, .showTabPanda, .snapPaneDividersToRatios,
                 .compactTabBar, .switchTabsOnHover,
                 .expandedWindowSearch, .showCloseButtonOnActiveTab, .keepSameAppTabsTogether: false
            case .addWindowsByDragging, .revealTabBarFromMenuBar, .selectAutomaticallyAddedTabs,
                 .switchTabsOnScroll, .tabHoverPreview, .snapWorkspaceToEdges, .equalizePanesOnDividerDoubleClick,
                 .showTabAudioIndicators, .shortenCommonTabPrefixes, .showReleaseNotesAfterUpdate: true
            }
        }

        /// Settings turned off when this one is turned on, since tab icons can't be hidden and shown at once.
        var conflictingSettings: [Setting] {
            switch self {
            case .hideTabIcons: [.showTabIconsOnly, .underlayTabIcons, .groupTabsByApp]
            case .showTabIconsOnly, .underlayTabIcons: [.hideTabIcons]
            case .groupTabsByApp: [.hideTabIcons]
            default: []
            }
        }
    }

    private var managedWindowMoveAction: ManagedWindowMoveAction {
        let defaults = UserDefaults.standard
        let key = "managedWindowMoveAction"
        if let value = defaults.string(forKey: key) {
            guard let action = ManagedWindowMoveAction(rawValue: value) else {
                WindowAccess.logger.error("Invalid managed window move action: \(value, privacy: .public)")
                return .follow
            }
            return action
        }
        let legacy = defaults.object(forKey: "returnDraggedWindowsToPanes") as? Bool
        let action = ManagedWindowMoveAction.migrated(from: legacy)
        defaults.set(action.rawValue, forKey: key)
        return action
    }

    private func isSettingEnabled(_ setting: Setting) -> Bool {
        UserDefaults.standard.object(forKey: setting.rawValue) as? Bool ?? setting.defaultValue
    }

    private func loadShortcutConfiguration() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: "keyboardShortcutConfiguration") {
            do {
                shortcutConfiguration = try JSONDecoder().decode(KeyboardShortcutConfiguration.self, from: data)
                return
            } catch {
                WindowAccess.logger
                    .error("Could not read keyboard shortcuts: \(error.localizedDescription, privacy: .public)")
                shortcutConfiguration = .defaults
                saveShortcutConfiguration()
                return
            }
        }
        shortcutConfiguration = .defaults
        if defaults.object(forKey: "controlTabSwitching") as? Bool == false {
            shortcutConfiguration.setEnabled(false, for: .nextTab)
            shortcutConfiguration.setEnabled(false, for: .previousTab)
        }
        saveShortcutConfiguration()
    }

    private func saveShortcutConfiguration() {
        do {
            let data = try JSONEncoder().encode(shortcutConfiguration)
            UserDefaults.standard.set(data, forKey: "keyboardShortcutConfiguration")
        } catch {
            WindowAccess.logger
                .error("Could not save keyboard shortcuts: \(error.localizedDescription, privacy: .public)")
            activeController?.showNotice(.attention(L("ショートカット設定を保存できませんでした: %@", error.localizedDescription)))
        }
    }

    private func loadMouseGestureConfiguration() {
        let defaults = UserDefaults.standard
        let key = "mouseGestureConfiguration"
        if let data = defaults.data(forKey: key) {
            do {
                mouseGestureConfiguration = try JSONDecoder().decode(MouseGestureConfiguration.self, from: data)
                return
            } catch {
                WindowAccess.logger
                    .error("Could not read mouse gestures: \(error.localizedDescription, privacy: .public)")
            }
        }
        mouseGestureConfiguration = .defaults
        // Gestures were first a single on/off setting.
        mouseGestureConfiguration.isEnabled = defaults.object(forKey: "mouseGestures") as? Bool ?? false
        defaults.removeObject(forKey: "mouseGestures")
        saveMouseGestureConfiguration()
    }

    private func saveMouseGestureConfiguration() {
        do {
            let data = try JSONEncoder().encode(mouseGestureConfiguration)
            UserDefaults.standard.set(data, forKey: "mouseGestureConfiguration")
        } catch {
            WindowAccess.logger
                .error("Could not save mouse gestures: \(error.localizedDescription, privacy: .public)")
            activeController?.showNotice(.attention(L("マウスジェスチャー設定を保存できませんでした: %@", error.localizedDescription)))
        }
    }

    private func setMouseGestureConfiguration(_ configuration: MouseGestureConfiguration) {
        mouseGestureConfiguration = configuration
        mouseGestures.configuration = configuration
        saveMouseGestureConfiguration()
    }

    private func setShortcutConfiguration(_ configuration: KeyboardShortcutConfiguration) {
        shortcutConfiguration = configuration
        shortcutContext.reset()
        saveShortcutConfiguration()
        if workspaceMenu != nil { updateWorkspaceMenu(workspaceMenu) }
        if tabMenu != nil { updateTabMenu(tabMenu) }
    }

    @objc private func toggleSetting(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String, let setting = Setting(rawValue: rawValue) else {
            return
        }
        let enabled = !isSettingEnabled(setting)
        setSetting(setting, enabled)
        sender.state = enabled ? .on : .off
        if enabled {
            for other in setting.conflictingSettings where isSettingEnabled(other) { setSetting(other, false) }
        }
    }

    private func setSetting(_ setting: Setting, _ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: setting.rawValue)
        switch setting {
        case .closeOnRelease:
            for controller in allControllers { controller.session.closesWindowsOnRelease = enabled }
        case .addWindowsByDragging:
            windowDrop.isEnabled = enabled
        case .returnFullScreenWindows:
            for controller in allControllers { controller.returnsFullScreenWindows = enabled }
        case .deleteEmptyWorkspaces:
            for controller in allControllers { controller.deletesWhenEmpty = enabled }
        case .wrapCrowdedTabs:
            for controller in allControllers { controller.setWrapsCrowdedTabs(enabled) }
        case .showTabIconsOnly:
            for controller in allControllers { controller.setShowsTabIconsOnly(enabled) }
        case .underlayTabIcons:
            for controller in allControllers { controller.setUnderlaysTabIcons(enabled) }
        case .hideTabIcons:
            for controller in allControllers { controller.setHidesTabIcons(enabled) }
        case .groupTabsByApp:
            for controller in allControllers { controller.setGroupsTabsByApp(enabled) }
        case .colorTabsByApp:
            for controller in allControllers { controller.setColorsTabsByApp(enabled) }
        case .showTabPanda:
            for controller in allControllers { controller.setShowsTabPanda(enabled) }
        case .shortenCommonTabPrefixes:
            for controller in allControllers { controller.setShortensCommonTabPrefixes(enabled) }
        case .keepSameAppTabsTogether:
            for controller in allControllers { controller.session.keepsSameAppTabsTogether = enabled }
        case .showCloseButtonOnActiveTab:
            for controller in allControllers { controller.setShowsCloseButtonOnActiveTab(enabled) }
        case .compactTabBar:
            for controller in allControllers { controller.setCompactTabBar(enabled) }
        case .switchTabsOnHover:
            for controller in allControllers { controller.setSwitchesTabsOnHover(enabled) }
        case .switchTabsOnScroll:
            for controller in allControllers { controller.setSwitchesTabsOnScroll(enabled) }
        case .tabHoverPreview:
            for controller in allControllers { controller.setShowsTabHoverPreview(enabled) }
        case .snapWorkspaceToEdges:
            for controller in allControllers { controller.setSnapsToScreenEdges(enabled) }
        case .equalizePanesOnDividerDoubleClick:
            for controller in allControllers { controller.setEqualizesPanesOnDividerDoubleClick(enabled) }
        case .snapPaneDividersToRatios:
            for controller in allControllers { controller.setSnapsPaneDividersToRatios(enabled) }
        case .showTabAudioIndicators:
            for controller in allControllers { controller.setShowsAudioIndicators(enabled) }
        case .selectAutomaticallyAddedTabs:
            autoGrouping.selectsAddedWindows = enabled
        case .expandedWindowSearch:
            updateTabMenu(tabMenu)
        case .autoHideNewWorkspaces, .revealTabBarFromMenuBar, .showReleaseNotesAfterUpdate:
            break
        }
    }

    private func buildMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        let updateItem = NSMenuItem(
            title: L("アップデートを確認…"), action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
            keyEquivalent: ""
        )
        updateItem.target = updater
        appMenu.addItem(updateItem)
        let notesItem = appMenu.addItem(
            withTitle: L("新機能…"), action: releaseNotes.hasNotes ? #selector(showReleaseNotes) : nil, keyEquivalent: ""
        )
        notesItem.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: L("WindowDock を終了"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"
        )
        appItem.submenu = appMenu
        menu.addItem(appItem)

        let workspaceItem = NSMenuItem()
        workspaceMenu = NSMenu(title: L("ワークスペース"))
        workspaceMenu.delegate = self
        workspaceItem.submenu = workspaceMenu
        menu.addItem(workspaceItem)

        let tabItem = NSMenuItem()
        tabMenu = NSMenu(title: L("タブ"))
        tabMenu.delegate = self
        tabItem.submenu = tabMenu
        menu.addItem(tabItem)

        let viewItem = NSMenuItem()
        viewMenu = NSMenu(title: L("表示"))
        viewMenu.delegate = self
        viewItem.submenu = viewMenu
        menu.addItem(viewItem)

        let settingsItem = NSMenuItem()
        settingsMenu = NSMenu(title: L("設定"))
        settingsMenu.delegate = self
        updateSettingsMenu(settingsMenu)
        settingsItem.submenu = settingsMenu
        menu.addItem(settingsItem)

        NSApp.mainMenu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === workspaceMenu {
            updateWorkspaceMenu(menu)
        } else if menu === tabMenu {
            updateTabMenu(menu)
        } else if menu === viewMenu {
            updateViewMenu(menu)
        } else if menu === settingsMenu {
            updateSettingsMenu(menu)
        }
    }

    private func updateWorkspaceMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let newWorkspaceItem = menu.addItem(
            withTitle: L("新規ワークスペース"), action: #selector(newWorkspace), keyEquivalent: ""
        )
        setKeyEquivalent(for: newWorkspaceItem, action: .newWorkspace)
        menu.addItem(withTitle: L("ワークスペース名を変更…"), action: #selector(renameWorkspace), keyEquivalent: "")
        let close = menu.addItem(
            withTitle: L("ワークスペースを閉じる"), action: #selector(closeWorkspace), keyEquivalent: ""
        )
        setKeyEquivalent(for: close, action: .closeWorkspace)
        menu.addItem(withTitle: L("ワークスペースを削除…"), action: #selector(deleteWorkspace), keyEquivalent: "")
        menu.addItem(
            withTitle: L("新しいウィンドウを自動で追加するアプリ…"),
            action: activeController.map(primary(of:))?.canChooseAutoGroupApplications == true
                ? #selector(chooseAutoGroupApplications) : nil,
            keyEquivalent: ""
        )
        menu.addItem(.separator())
        let switchable = controllers.filter { !$0.window.isMiniaturized }.count > 1
        let nextWorkspace = menu.addItem(
            withTitle: L("次のワークスペース"), action: switchable ? #selector(selectNextWorkspace) : nil,
            keyEquivalent: ""
        )
        setKeyEquivalent(for: nextWorkspace, action: .nextWorkspace)
        let previousWorkspace = menu.addItem(
            withTitle: L("前のワークスペース"), action: switchable ? #selector(selectPreviousWorkspace) : nil,
            keyEquivalent: ""
        )
        setKeyEquivalent(for: previousWorkspace, action: .previousWorkspace)
        menu.addItem(
            withTitle: L("全てのワークスペースを現在のワークスペースに統合"),
            action: controllers.count > 1 ? #selector(mergeAllWorkspaces) : nil, keyEquivalent: ""
        )
        menu.addItem(.separator())
        let minimize = menu.addItem(withTitle: L("最小化"), action: #selector(minimizeWorkspace), keyEquivalent: "")
        setKeyEquivalent(for: minimize, action: .minimizeWorkspace)
        menu.addItem(withTitle: L("最大化 / 復元"), action: #selector(maximizeWorkspace), keyEquivalent: "")
        menu.addItem(.separator())
        let active = activeController.map(primary(of:))
        for controller in controllers {
            let item = NSMenuItem(
                title: "\(controller.name) — " + L("%d個のウィンドウ", controller.session.windows.count),
                action: #selector(showWorkspace(_:)), keyEquivalent: ""
            )
            item.target = self
            item.representedObject = controller
            item.state = controller === active ? .on : .off
            menu.addItem(item)
        }
        appendClosedWorkspaces(to: menu)
    }

    private func setKeyEquivalent(for item: NSMenuItem, action: KeyboardShortcutAction) {
        guard let shortcut = shortcutConfiguration.binding(for: action) else {
            item.keyEquivalent = ""
            item.keyEquivalentModifierMask = []
            return
        }
        item.keyEquivalent = shortcut.keyCode == 48 ? "\t" : shortcut.characters
        var modifiers: NSEvent.ModifierFlags = []
        if shortcut.modifiers.contains(.command) { modifiers.insert(.command) }
        if shortcut.modifiers.contains(.control) { modifiers.insert(.control) }
        if shortcut.modifiers.contains(.option) { modifiers.insert(.option) }
        if shortcut.modifiers.contains(.shift) { modifiers.insert(.shift) }
        item.keyEquivalentModifierMask = modifiers
    }

    private func updateTabMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let newTab = menu.addItem(withTitle: L("新しいタブ"), action: #selector(newTab), keyEquivalent: "")
        setKeyEquivalent(for: newTab, action: .newTab)
        let addWindows = menu.addItem(
            withTitle: L("ウィンドウを追加…"), action: #selector(showPicker), keyEquivalent: ""
        )
        setKeyEquivalent(for: addWindows, action: .addWindows)
        let release = menu.addItem(withTitle: L("選択中のタブを解除"), action: #selector(removeSelected), keyEquivalent: "")
        setKeyEquivalent(for: release, action: .releaseTab)
        menu.addItem(withTitle: L("選択中のタブのウィンドウを閉じる"), action: #selector(closeSelectedWindow), keyEquivalent: "")
        let nextTab = menu.addItem(
            withTitle: L("次のタブ"), action: #selector(selectNextTab), keyEquivalent: ""
        )
        nextTab.target = self
        setKeyEquivalent(for: nextTab, action: .nextTab)
        let previousTab = menu.addItem(
            withTitle: L("前のタブ"), action: #selector(selectPreviousTab), keyEquivalent: ""
        )
        previousTab.target = self
        setKeyEquivalent(for: previousTab, action: .previousTab)
        let previousUsedTab = menu.addItem(
            withTitle: L("直前に使ったタブ"), action: #selector(selectPreviousUsedTab), keyEquivalent: ""
        )
        previousUsedTab.target = self
        setKeyEquivalent(for: previousUsedTab, action: .previousUsedTab)
        previousUsedTab.isEnabled = activeController?.session.canSelectPreviousUsedTab == true
        let search = menu.addItem(
            withTitle: L("ウィンドウを検索…"), action: #selector(searchWindows), keyEquivalent: ""
        )
        search.target = self
        setKeyEquivalent(for: search, action: .findWindow)
        search.isEnabled = controllers.contains { !$0.session.tabIDs.isEmpty }
            || (isSettingEnabled(.expandedWindowSearch) && activeController != nil)
        let sortMenu = NSMenu()
        sortMenu.addItem(withTitle: L("アプリ名順"), action: #selector(sortTabsByApplicationName), keyEquivalent: "")
        sortMenu.addItem(withTitle: L("ウィンドウ名順"), action: #selector(sortTabsByWindowTitle), keyEquivalent: "")
        sortMenu.items.forEach { $0.target = self }
        let sort = menu.addItem(withTitle: L("タブを並べ替え"), action: nil, keyEquivalent: "")
        sort.submenu = sortMenu
        sort.isEnabled = (activeController?.session.tabEntries.count ?? 0) > 1
        let populatedWorkspaces = controllers.filter { !$0.session.tabIDs.isEmpty }
        guard !populatedWorkspaces.isEmpty else { return }
        let active = activeController.map(primary(of:))
        menu.addItem(.separator())
        for controller in populatedWorkspaces {
            let workspaceItem = menu.addItem(
                withTitle: "\(controller.name) — " + L("%d個のウィンドウ", controller.session.windows.count),
                action: nil, keyEquivalent: ""
            )
            workspaceItem.isEnabled = false
            for (index, id) in controller.session.tabIDs.enumerated() {
                let item = menu.addItem(
                    withTitle: controller.session.managedByID[id]?.tabLabel ?? L("新しいタブ"),
                    action: #selector(showWorkspaceWindow(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.indentationLevel = 1
                item.representedObject = WorkspaceWindowRef(controller: controller, id: id)
                item.state = controller.session.selectedID == id ? .mixed : .off
                if controller === active, let number = KeyboardShortcutAction.shortcutNumber(at: index) {
                    let action = KeyboardShortcutAction.allCases.first { $0.tabNumber == number }
                    if let action { setKeyEquivalent(for: item, action: action) }
                }
            }
        }
    }

    private func updateViewMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let active = activeController
        let autoHide = menu.addItem(
            withTitle: L("タブバーを自動的に隠す"), action: #selector(toggleAutoHideTabs), keyEquivalent: ""
        )
        autoHide.target = self
        autoHide.state = active?.autoHideTabs == true ? .on : .off
        if let active {
            let position = menu.addItem(withTitle: L("タブバーの位置"), action: nil, keyEquivalent: "")
            position.submenu = active.tabBarPositionMenu()
            let pane = menu.addItem(withTitle: L("ペイン"), action: nil, keyEquivalent: "")
            pane.submenu = active.activePaneMenu()
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: L("列数を1 / 2に切替"), action: #selector(toggleSplit), keyEquivalent: "")
        menu.addItem(withTitle: L("行数を1 / 2に切替"), action: #selector(toggleStackedSplit), keyEquivalent: "")
    }

    private func updateSettingsMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let settings: [(Setting, String)] = [
            (.addWindowsByDragging, "ウィンドウをドラッグしてワークスペースに追加する"),
            (.returnFullScreenWindows, "フルスクリーンのウィンドウもペインに戻す"),
            (.deleteEmptyWorkspaces, "空になったワークスペースを自動的に削除する"),
            (.selectAutomaticallyAddedTabs, "自動で追加したウィンドウのタブに切り替える"),
            (.autoHideNewWorkspaces, "新しいワークスペースではタブバーを自動的に隠す"),
            (.revealTabBarFromMenuBar, "メニューバーにカーソルを合わせると隠したタブバーを表示する"),
            (.wrapCrowdedTabs, "タブが収まらないときは2段にする"),
            (.showTabIconsOnly, "タブにアイコンだけを表示する（ウィンドウ名を隠す）"),
            (.hideTabIcons, "タブにアイコンを表示しない（ウィンドウ名だけを表示する）"),
            (.groupTabsByApp, "同じアプリのタブをアイコン1つにまとめ、ホバーしてウィンドウを選ぶ"),
            (.underlayTabIcons, "タブのアイコンを薄くしてウィンドウ名と重ねる（名前を長く表示する）"),
            (.shortenCommonTabPrefixes, "同じアプリのタブ名の共通部分を省略する"),
            (.keepSameAppTabsTogether, "同じアプリのタブを隣り合わせにする"),
            (.colorTabsByApp, "アプリごとにタブの色を変える"),
            (.showTabPanda, "選択中のタブにパンダを表示する"),
            (.showCloseButtonOnActiveTab, "「×」ボタンを選択中のタブにだけ表示する"),
            (.compactTabBar, "タブバーをコンパクトにする"),
            (.switchTabsOnHover, "タブにカーソルを合わせると切り替える"),
            (.switchTabsOnScroll, "スクロールでタブを切り替える"),
            (.tabHoverPreview, "タブにカーソルを合わせるとプレビューを表示する"),
            (.snapWorkspaceToEdges, "ワークスペースを画面端にスナップする"),
            (.equalizePanesOnDividerDoubleClick, "ペインの境界をダブルクリックして均等にする"),
            (.snapPaneDividersToRatios, "ペインの境界をきりのよい比率に吸着させる"),
            (.showTabAudioIndicators, "音声を再生中のタブにスピーカーを表示する"),
            (.expandedWindowSearch, "ウィンドウ検索に未登録のウィンドウとアプリを含める"),
        ]
        for (setting, title) in settings {
            let item = menu.addItem(withTitle: L(title), action: #selector(toggleSetting(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = setting.rawValue
            item.state = isSettingEnabled(setting) ? .on : .off
            if setting == .underlayTabIcons {
                let opacity = menu.addItem(withTitle: L("重ねたアイコンの不透明度"), action: nil, keyEquivalent: "")
                opacity.indentationLevel = 1
                opacity.submenu = underlaidTabIconOpacitySettings.menu()
            }
            if setting == .colorTabsByApp {
                let colors = menu.addItem(withTitle: L("タブの色"), action: nil, keyEquivalent: "")
                colors.indentationLevel = 1
                let colorsMenu = NSMenu()
                for style in TabAppColorStyle.allCases {
                    let item = colorsMenu.addItem(withTitle: L(style.title),
                                                  action: #selector(selectTabAppColorStyle(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = style.rawValue
                    item.state = style == tabAppColorStyleSettings.style ? .on : .off
                }
                colors.submenu = colorsMenu
            }
        }
        menu.addItem(.separator())
        let launchAtLogin = menu.addItem(
            withTitle: L("ログイン時にWindowDockを開く"),
            action: #selector(toggleLaunchAtLogin(_:)),
            keyEquivalent: ""
        )
        launchAtLogin.target = self
        launchAtLoginMenuItem = launchAtLogin
        updateLaunchAtLoginMenuItem()
        let automaticChecks = menu.addItem(
            withTitle: L("アップデートを自動的に確認する"),
            action: #selector(toggleAutomaticUpdateChecks(_:)),
            keyEquivalent: ""
        )
        automaticChecks.target = self
        automaticChecks.state = updater.updater.automaticallyChecksForUpdates ? .on : .off
        let automaticDownloads = menu.addItem(
            withTitle: L("アップデートを自動でダウンロードしてインストールする"),
            action: #selector(toggleAutomaticallyDownloadsUpdates(_:)),
            keyEquivalent: ""
        )
        automaticDownloads.target = self
        automaticDownloads.state = updater.updater.automaticallyDownloadsUpdates ? .on : .off
        automaticDownloads.isEnabled = updater.updater.allowsAutomaticUpdates
        automaticallyDownloadsUpdatesMenuItem = automaticDownloads
        let showsNotes = menu.addItem(
            withTitle: L("更新後に新機能を表示する"), action: #selector(toggleSetting(_:)), keyEquivalent: ""
        )
        showsNotes.target = self
        showsNotes.representedObject = Setting.showReleaseNotesAfterUpdate.rawValue
        showsNotes.state = isSettingEnabled(.showReleaseNotesAfterUpdate) ? .on : .off
        let restoreItem = menu.addItem(withTitle: L("起動時の復元"), action: nil, keyEquivalent: "")
        let restoreMenu = NSMenu()
        for behavior in StartupRestoreBehavior.allCases {
            let item = restoreMenu.addItem(
                withTitle: L(behavior.title),
                action: #selector(selectStartupRestoreBehavior(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = behavior.rawValue
            item.state = behavior == startupRestoreBehavior ? .on : .off
        }
        restoreItem.submenu = restoreMenu
        menu.addItem(withTitle: L("タブバーを隠すまでの秒数") + "…", action: #selector(editTabBarHideDelay), keyEquivalent: "")
            .target = self
        menu.addItem(
            withTitle: L("自動で隠したタブバーを表示するまでの秒数") + "…",
            action: #selector(editTabBarRevealDelay),
            keyEquivalent: ""
        ).target = self
        menu.addItem(
            withTitle: L("縦タブバーの幅（ポイント）") + "…",
            action: #selector(editVerticalTabBarWidth),
            keyEquivalent: ""
        ).target = self
        menu.addItem(
            withTitle: L("ペインの境界の幅（ポイント）") + "…",
            action: #selector(editPaneDividerWidth),
            keyEquivalent: ""
        ).target = self
        menu.addItem(
            withTitle: L("タブのプレビューを表示するまでの秒数") + "…",
            action: #selector(editTabPreviewDelay),
            keyEquivalent: ""
        ).target = self
        menu.addItem(
            withTitle: L("ホバー時にタブが切り替わるまでの秒数") + "…",
            action: #selector(editTabHoverSwitchDelay),
            keyEquivalent: ""
        ).target = self
        menu.addItem(withTitle: L("タブバーの不透明度"), action: nil, keyEquivalent: "").submenu =
            tabBarOpacitySettings.menu()
        let newWorkspacePosition = menu.addItem(
            withTitle: L("新しいワークスペースのタブバー位置"),
            action: nil,
            keyEquivalent: ""
        )
        let positionMenu = NSMenu()
        for position in TabBarPosition.allCases {
            let item = positionMenu.addItem(
                withTitle: position.title,
                action: #selector(selectNewWorkspaceTabBarPosition(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = position.rawValue
            item.state = position == newWorkspaceTabBarPositionSettings.position ? .on : .off
        }
        newWorkspacePosition.submenu = positionMenu
        newWorkspaceTabBarPositionMenu = positionMenu
        let newTabPosition = menu.addItem(withTitle: L("新しいタブの追加位置"), action: nil, keyEquivalent: "")
        let newTabPositionMenu = NSMenu()
        for position in NewTabInsertionPosition.allCases {
            let item = newTabPositionMenu.addItem(
                withTitle: L(position.title),
                action: #selector(selectNewTabInsertionPosition(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = position.rawValue
            item.state = position == newTabInsertionSettings.position ? .on : .off
        }
        newTabPosition.submenu = newTabPositionMenu
        self.newTabInsertionPositionMenu = newTabPositionMenu
        let applicationLanguage = menu.addItem(withTitle: L("アプリの言語"), action: nil, keyEquivalent: "")
        let applicationLanguageMenu = NSMenu()
        for choice in ApplicationLanguageChoice.allCases {
            let item = applicationLanguageMenu.addItem(
                withTitle: choice.title,
                action: #selector(selectApplicationLanguage(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = choice.rawValue
            item.state = choice == applicationLanguageSettings.choice ? .on : .off
        }
        applicationLanguage.submenu = applicationLanguageMenu
        self.applicationLanguageMenu = applicationLanguageMenu
        menu.addItem(.separator())
        let shortcuts = menu.addItem(
            withTitle: L("キーボードショートカット…"),
            action: #selector(showKeyboardShortcutSettings),
            keyEquivalent: ","
        )
        shortcuts.target = self
        shortcuts.keyEquivalentModifierMask = [.command]
        menu.addItem(withTitle: L("マウスジェスチャー…"), action: #selector(showMouseGestureSettings), keyEquivalent: "")
            .target = self
        let moveAction = menu.addItem(withTitle: L("ウィンドウを直接動かしたとき"), action: nil, keyEquivalent: "")
        let moveMenu = NSMenu()
        for action in ManagedWindowMoveAction.allCases {
            let title: String
            switch action {
            case .follow: title = "ワークスペースを追従させる"
            case .returnToPane: title = "ペインに戻す"
            case .nothing: title = "何もしない"
            }
            let item = moveMenu.addItem(
                withTitle: L(title), action: #selector(selectManagedWindowMoveAction(_:)), keyEquivalent: ""
            )
            item.target = self
            item.representedObject = action.rawValue
            item.state = action == managedWindowMoveAction ? .on : .off
        }
        moveAction.submenu = moveMenu
        menu.addItem(.separator())
        let closeButton = menu.addItem(withTitle: L("タブの「×」ボタンを押したとき"), action: nil, keyEquivalent: "")
        let closeButtonMenu = NSMenu()
        for (closesWindow, title) in [(false, "タブを解除"), (true, "ウィンドウを閉じる")] {
            let item = closeButtonMenu.addItem(
                withTitle: L(title), action: #selector(selectTabCloseButtonAction(_:)), keyEquivalent: ""
            )
            item.target = self
            item.representedObject = closesWindow
            item.state = closesWindow == isSettingEnabled(.closeOnRelease) ? .on : .off
        }
        closeButton.submenu = closeButtonMenu
        let outsideDrop = menu.addItem(withTitle: L("タブをワークスペースの外にドロップしたとき"), action: nil, keyEquivalent: "")
        outsideDrop.submenu = tabOutsideDropSettings.menu()
    }

    @objc private func selectTabCloseButtonAction(_ sender: NSMenuItem) {
        guard let closesWindow = sender.representedObject as? Bool else { return }
        setSetting(.closeOnRelease, closesWindow)
    }

    @objc private func toggleAutomaticUpdateChecks(_ sender: NSMenuItem) {
        updater.updater.automaticallyChecksForUpdates.toggle()
        sender.state = updater.updater.automaticallyChecksForUpdates ? .on : .off
        automaticallyDownloadsUpdatesMenuItem?.isEnabled = updater.updater.allowsAutomaticUpdates
        automaticallyDownloadsUpdatesMenuItem?.state = updater.updater.automaticallyDownloadsUpdates ? .on : .off
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        let service = SMAppService.mainApp
        var registrationChanged = false
        do {
            if service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            } else {
                try service.register()
            }
            registrationChanged = true
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L("ログイン項目を変更できませんでした")
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: L("閉じる"))
            alert.runModal()
        }
        updateLaunchAtLoginMenuItem()
        if registrationChanged, service.status == .requiresApproval {
            let alert = NSAlert()
            alert.messageText = L("ログイン項目の許可が必要です")
            alert.informativeText = L("システム設定の「一般」→「ログイン項目」でWindowDockを有効にしてください。")
            alert.addButton(withTitle: L("閉じる"))
            alert.runModal()
        }
    }

    private func updateLaunchAtLoginMenuItem() {
        let status = SMAppService.mainApp.status
        launchAtLoginMenuItem?.state = status == .enabled || status == .requiresApproval ? .on : .off
    }

    @objc private func selectStartupRestoreBehavior(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let behavior = StartupRestoreBehavior(rawValue: rawValue)
        else { return }
        UserDefaults.standard.set(behavior.rawValue, forKey: "startupRestoreBehavior")
        for item in sender.menu?.items ?? [] {
            item.state = (item.representedObject as? String) == behavior.rawValue ? .on : .off
        }
    }

    @objc private func toggleAutomaticallyDownloadsUpdates(_ sender: NSMenuItem) {
        guard updater.updater.allowsAutomaticUpdates else { return }
        updater.updater.automaticallyDownloadsUpdates.toggle()
        sender.state = updater.updater.automaticallyDownloadsUpdates ? .on : .off
    }

    @objc private func editTabBarHideDelay() {
        guard tabBarHideDelaySettings.edit() else { return }
        let delay = tabBarHideDelaySettings.seconds
        for controller in allControllers { controller.tabBarHideDelay = delay }
    }

    @objc private func editTabBarRevealDelay() {
        guard tabBarRevealDelaySettings.edit() else { return }
        let delay = tabBarRevealDelaySettings.seconds
        for controller in allControllers { controller.setAutoHiddenTabBarRevealDelay(delay) }
    }

    @objc private func editVerticalTabBarWidth() {
        guard verticalTabBarWidthSettings.edit() else { return }
        let width = verticalTabBarWidthSettings.points
        for controller in allControllers { controller.setVerticalTabBarWidth(width) }
    }

    @objc private func editPaneDividerWidth() {
        guard paneDividerWidthSettings.edit() else { return }
        let width = paneDividerWidthSettings.points
        for controller in allControllers { controller.setPaneDividerWidth(width) }
    }

    @objc private func editTabPreviewDelay() {
        guard tabPreviewSettings.edit() else { return }
        let delay = tabPreviewSettings.seconds
        for controller in allControllers { controller.setTabHoverPreviewDelay(delay) }
    }

    @objc private func editTabHoverSwitchDelay() {
        guard tabHoverSwitchDelaySettings.edit() else { return }
        let delay = tabHoverSwitchDelaySettings.seconds
        for controller in allControllers { controller.setTabHoverSwitchDelay(delay) }
    }

    @objc private func selectNewWorkspaceTabBarPosition(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let position = TabBarPosition(rawValue: rawValue)
        else { return }
        newWorkspaceTabBarPositionSettings.setPosition(position)
        newWorkspaceTabBarPositionMenu?.items.forEach {
            $0.state = ($0.representedObject as? String) == position.rawValue ? .on : .off
        }
    }

    @objc private func selectTabAppColorStyle(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let style = TabAppColorStyle(rawValue: rawValue)
        else { return }
        tabAppColorStyleSettings.setStyle(style)
        for controller in allControllers { controller.setTabAppColorStyle(style) }
    }

    @objc private func selectNewTabInsertionPosition(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let position = NewTabInsertionPosition(rawValue: rawValue)
        else { return }
        newTabInsertionSettings.setPosition(position)
        newTabInsertionPositionMenu?.items.forEach {
            $0.state = ($0.representedObject as? String) == position.rawValue ? .on : .off
        }
        for controller in allControllers { controller.setNewTabInsertionPosition(position) }
    }

    @objc private func selectApplicationLanguage(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let choice = ApplicationLanguageChoice(rawValue: rawValue),
              choice != applicationLanguageSettings.choice
        else { return }
        applicationLanguageSettings.setChoice(choice)
        applicationLanguageMenu?.items.forEach {
            $0.state = ($0.representedObject as? String) == choice.rawValue ? .on : .off
        }
        let alert = NSAlert()
        alert.messageText = L("言語設定を保存しました")
        alert.informativeText = L("WindowDockを終了して再度開くと反映されます。")
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    /// Saved workspaces that are not open right now; each can be reopened or deleted.
    private func appendClosedWorkspaces(to menu: NSMenu) {
        let open = Set(controllers.map(\.name))
        let closed = SavedLayout.load().filter { !open.contains($0.name) }
        guard !closed.isEmpty else { return }
        menu.addItem(.separator())
        menu.addItem(withTitle: L("閉じているワークスペース"), action: nil, keyEquivalent: "").isEnabled = false
        for workspace in closed {
            let item = NSMenuItem(title: summary(of: workspace), action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            let reopen = NSMenuItem(title: L("開く"), action: #selector(reopenSavedWorkspace(_:)), keyEquivalent: "")
            let delete = NSMenuItem(
                title: L("ワークスペースを削除…"), action: #selector(deleteSavedWorkspace(_:)), keyEquivalent: ""
            )
            for entry in [reopen, delete] {
                entry.target = self
                entry.representedObject = workspace.name
                submenu.addItem(entry)
            }
            item.submenu = submenu
            menu.addItem(item)
        }
    }

    @objc private func reopenSavedWorkspace(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String,
              let workspace = SavedLayout.load().first(where: { $0.name == name })
        else { return }
        if workspace.windows.isEmpty {
            let controller = addWorkspace(name: name)
            controller.restoreFrame(workspace)
            controller.autoGroupBundleIDs = workspace.autoGroupBundleIDs ?? []
            controller.restoreLayout(workspace)
            controller.showPicker()
        } else {
            WorkspaceRestore.start([workspace]) { self.addWorkspace(name: $0) }
        }
    }

    @objc private func deleteSavedWorkspace(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        let alert = NSAlert()
        alert.messageText = L("ワークスペース「%@」を削除しますか？", name)
        alert.informativeText = L("閉じるだけでは前回の構成に残ります。削除すると次回の復元候補からも外れます。")
        alert.addButton(withTitle: L("削除"))
        alert.addButton(withTitle: L("キャンセル"))
        if alert.runModal() == .alertFirstButtonReturn { SavedLayout.remove(named: name) }
    }

    private final class WorkspaceWindowRef: NSObject {
        let controller: WorkspaceController
        let id: UUID
        init(controller: WorkspaceController, id: UUID) {
            self.controller = controller
            self.id = id
        }
    }

    @objc private func showWorkspace(_ sender: NSMenuItem) {
        guard let controller = sender.representedObject as? WorkspaceController else { return }
        activation.show(controller)
    }

    @objc private func showWorkspaceWindow(_ sender: NSMenuItem) {
        guard let ref = sender.representedObject as? WorkspaceWindowRef else { return }
        activation.show(ref.id, in: ref.controller)
    }

    // MARK: Workspaces

    @objc private func newWorkspace() { addWorkspace() }

    @discardableResult
    private func addWorkspace(name: String? = nil, dropPoint: NSPoint? = nil) -> WorkspaceController {
        let controller = WorkspaceController(name: name ?? nextWorkspaceName())
        configure(controller)
        controller.onAutoDelete = { [weak self] controller in
            guard let self, !self.quitting, self.controllers.contains(where: { $0 === controller }) else { return }
            self.tabTransfer.clear()
            self.controllers.removeAll { $0 === controller }
            self.autoGrouping.refresh()
        }
        controller.autoGrouping = autoGrouping
        controller.spaceGroup.makeWorkspace = { [weak self, weak controller] in
            guard let self, !self.quitting, let controller else { return nil }
            return self.makeSpaceWorkspace(for: controller)
        }
        if let dropPoint,
           let screen = NSScreen.screens.first(where: { $0.frame.contains(dropPoint) }) ?? NSScreen.main
        {
            let visible = screen.visibleFrame
            let size = controller.window.frame.size
            let x = min(max(dropPoint.x - size.width / 2, visible.minX), max(visible.minX, visible.maxX - size.width))
            let y = min(
                max(dropPoint.y - size.height + 20, visible.minY),
                max(visible.minY, visible.maxY - size.height)
            )
            controller.window.setFrameOrigin(NSPoint(x: x, y: y))
        } else if let origin = activeController?.window.frame.origin {
            controller.window.setFrameOrigin(NSPoint(x: origin.x + 30, y: origin.y - 30))
        }
        controllers.append(controller)
        controller.bringToFront()
        return controller
    }

    /// A workspace standing in for `primary` on another desktop: set up alike, but neither listed nor saved; asking
    /// to close, rename or delete it does so to `primary`.
    private func makeSpaceWorkspace(for primary: WorkspaceController) -> WorkspaceController {
        let controller = WorkspaceController(name: primary.name)
        // Joined first, so that its changes save `primary`, not an empty workspace of the same name.
        controller.join(primary.spaceGroup)
        configure(controller)
        controller.setAutoHideTabs(primary.autoHideTabs)
        controller.setTabBarPosition(primary.tabBarPosition)
        return controller
    }

    /// The workspace the user opened that `controller` stands in for on another desktop, or `controller` itself.
    private func primary(of controller: WorkspaceController) -> WorkspaceController {
        controller.spaceGroup.primary ?? controller
    }

    private func configure(_ controller: WorkspaceController) {
        controller.session.closesWindowsOnRelease = isSettingEnabled(.closeOnRelease)
        controller.session.keepsSameAppTabsTogether = isSettingEnabled(.keepSameAppTabsTogether)
        controller.managedWindowMoveAction = managedWindowMoveAction
        controller.returnsFullScreenWindows = isSettingEnabled(.returnFullScreenWindows)
        controller.deletesWhenEmpty = isSettingEnabled(.deleteEmptyWorkspaces)
        controller.setAutoHideTabs(isSettingEnabled(.autoHideNewWorkspaces))
        controller.tabBarHideDelay = tabBarHideDelaySettings.seconds
        controller.setAutoHiddenTabBarRevealDelay(tabBarRevealDelaySettings.seconds)
        controller.setVerticalTabBarWidth(verticalTabBarWidthSettings.points)
        controller.setWrapsCrowdedTabs(isSettingEnabled(.wrapCrowdedTabs))
        controller.setShowsTabIconsOnly(isSettingEnabled(.showTabIconsOnly))
        controller.setUnderlaysTabIcons(isSettingEnabled(.underlayTabIcons))
        controller.setUnderlaidTabIconOpacity(underlaidTabIconOpacitySettings.opacity)
        controller.setHidesTabIcons(isSettingEnabled(.hideTabIcons))
        controller.setGroupsTabsByApp(isSettingEnabled(.groupTabsByApp))
        controller.setColorsTabsByApp(isSettingEnabled(.colorTabsByApp))
        controller.setShowsTabPanda(isSettingEnabled(.showTabPanda))
        controller.setTabAppColorStyle(tabAppColorStyleSettings.style)
        controller.setShortensCommonTabPrefixes(isSettingEnabled(.shortenCommonTabPrefixes))
        controller.setShowsCloseButtonOnActiveTab(isSettingEnabled(.showCloseButtonOnActiveTab))
        controller.setCompactTabBar(isSettingEnabled(.compactTabBar))
        controller.setTabBarOpacity(tabBarOpacitySettings.opacity)
        controller.setTabBarPosition(newWorkspaceTabBarPositionSettings.position)
        controller.setNewTabInsertionPosition(newTabInsertionSettings.position)
        controller.setSwitchesTabsOnHover(isSettingEnabled(.switchTabsOnHover))
        controller.setSwitchesTabsOnScroll(isSettingEnabled(.switchTabsOnScroll))
        controller.setSnapsToScreenEdges(isSettingEnabled(.snapWorkspaceToEdges))
        controller.setEqualizesPanesOnDividerDoubleClick(isSettingEnabled(.equalizePanesOnDividerDoubleClick))
        controller.setSnapsPaneDividersToRatios(isSettingEnabled(.snapPaneDividersToRatios))
        controller.setShowsAudioIndicators(isSettingEnabled(.showTabAudioIndicators))
        controller.setPaneDividerWidth(paneDividerWidthSettings.points)
        controller.setTabHoverSwitchDelay(tabHoverSwitchDelaySettings.seconds)
        controller.setShowsTabHoverPreview(isSettingEnabled(.tabHoverPreview))
        controller.setTabHoverPreviewDelay(tabPreviewSettings.seconds)
        controller.onClose = { [weak self] in self?.close($0) }
        controller.onSessionChange = { [weak self] controller in self?.persist(controller) }
        controller.onRename = { [weak self] in self?.rename($0) }
        controller.onDelete = { [weak self] in self?.delete($0) }
        controller.tabSearchItems = { [weak self] in self?.windowSearchItems() ?? [] }
        controller.onSuspend = { [weak self] in
            self?.shortcutContext.reset()
            self?.cancelWindowDrag()
            self?.tabTransfer.clear()
        }
        // The workspaces sharing its tabs on other desktops hold the same windows.
        controller.isRegisteredElsewhere = { [weak self, weak controller] candidate in
            guard let self, let controller else { return false }
            return self.allControllers.contains {
                !controller.spaceGroup.contains($0) && $0.session.contains(candidate)
            }
        }
        tabTransfer.attach(controller)
    }

    /// The first "Workspace N" not used by an open or saved workspace.
    private func nextWorkspaceName() -> String {
        let used = Set(controllers.map(\.name) + SavedLayout.load().map(\.name))
        workspaceCounter = 1
        while used.contains(L("ワークスペース %d", workspaceCounter)) { workspaceCounter += 1 }
        return L("ワークスペース %d", workspaceCounter)
    }

    @objc private func renameWorkspace() {
        if let controller = activeController { rename(controller) }
    }

    private func rename(_ controller: WorkspaceController) {
        let controller = primary(of: controller)
        let alert = NSAlert()
        alert.messageText = L("ワークスペース名を変更")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = controller.name
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: L("キャンセル"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let taken = Set(controllers.filter { $0 !== controller }.map(\.name) + SavedLayout.load().map(\.name))
        if !name.isEmpty, taken.contains(name) {
            let notice = NSAlert()
            notice.messageText = L("同じ名前のワークスペースが既にあります。")
            notice.runModal()
        } else if !name.isEmpty {
            SavedLayout.remove(named: controller.name)
            controller.name = name
            persist(controller)
        }
    }

    @objc private func closeWorkspace() {
        if let controller = activeController { close(controller) }
    }

    @objc private func selectNextWorkspace() { activation.cycle(1) }
    @objc private func selectPreviousWorkspace() { activation.cycle(-1) }

    @objc private func chooseAutoGroupApplications() {
        activeController.map(primary(of:))?.chooseAutoGroupApplications()
    }

    /// Moves every other workspace's windows into the active one and closes the emptied workspaces.
    @objc private func mergeAllWorkspaces() {
        guard let destination = activeController.map(primary(of:)) else { return }
        let others = controllers.filter { $0 !== destination }
        guard !others.isEmpty else { return }
        tabTransfer.clear()
        cancelWindowDrag()
        shortcutContext.reset()
        destination.absorbWorkspaces(others)
        for other in others {
            controllers.removeAll { $0 === other }
            SavedLayout.remove(named: other.name)
            other.finishClosing()
        }
        autoGrouping.refresh()
        persist(destination)
        activation.show(destination)
    }

    @objc private func deleteWorkspace() {
        if let controller = activeController { delete(controller) }
    }

    private func delete(_ controller: WorkspaceController) {
        let controller = primary(of: controller)
        let alert = NSAlert()
        alert.messageText = L("ワークスペース「%@」を削除しますか？", controller.name)
        alert.informativeText = L("閉じるだけでは前回の構成に残ります。削除すると次回の復元候補からも外れます。")
        alert.addButton(withTitle: L("削除"))
        alert.addButton(withTitle: L("キャンセル"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        close(controller, forget: true)
    }

    private func savedWorkspace(_ controller: WorkspaceController) -> SavedWorkspace {
        controller.savedWorkspace()
    }

    /// Saves a workspace that has windows or collects apps. A workspace being restored keeps its saved record.
    private func persist(_ controller: WorkspaceController) {
        let controller = primary(of: controller)
        guard !quitting, !controller.isRestoring else { return }
        let workspace = savedWorkspace(controller)
        if !workspace.windows.isEmpty || workspace.autoGroupBundleIDs != nil {
            SavedLayout.upsert([workspace])
        } else {
            SavedLayout.setAutoGroupBundleIDs([], forWorkspaceNamed: controller.name)
        }
    }

    /// Restores the workspace's windows to their original positions and closes it; closing the last workspace quits.
    /// A closed workspace stays in the saved layout unless `forget` is set.
    private func close(_ controller: WorkspaceController, forget: Bool = false) {
        let controller = primary(of: controller)
        tabTransfer.clear()
        if forget {
            SavedLayout.remove(named: controller.name)
        } else if controllers.count > 1 {
            persist(controller)
        }
        if controllers.count == 1 {
            skipLayoutSave = forget
            NSApp.terminate(nil)
            skipLayoutSave = false
            return
        }
        // The restored windows are still in the session; don't put them back into their panes.
        // The workspaces standing in for it on other desktops would otherwise take back the restored windows.
        controller.spaceGroup.closeMembers()
        let moveAction = controller.managedWindowMoveAction
        controller.managedWindowMoveAction = .nothing
        controller.returnsFullScreenWindows = false
        let failures = controller.session.restoreAll()
        if !failures.isEmpty {
            let alert = NSAlert()
            alert.messageText = L("一部のウィンドウを元に戻せませんでした")
            alert.informativeText = failures.joined(separator: "\n")
            alert.addButton(withTitle: L("閉じる"))
            alert.addButton(withTitle: L("戻って再試行"))
            if alert.runModal() == .alertSecondButtonReturn {
                controller.managedWindowMoveAction = moveAction
                controller.returnsFullScreenWindows = isSettingEnabled(.returnFullScreenWindows)
                return
            }
        }
        controllers.removeAll { $0 === controller }
        if forget { SavedLayout.remove(named: controller.name) }
        controller.finishClosing()
        autoGrouping.refresh()
        if let last = controllers.last { (last.spaceGroup.workspaceOnActiveDesktop ?? last).present() }
    }

    // MARK: Menu actions for the active workspace

    @objc private func showPicker() { activeController?.showPicker() }
    @objc private func showKeyboardShortcutSettings() {
        if shortcutSettingsWindow == nil {
            shortcutSettingsWindow = KeyboardShortcutSettingsWindow(configuration: shortcutConfiguration) {
                [weak self] in self?.setShortcutConfiguration($0)
            }
        }
        shortcutSettingsWindow?.show()
    }
    @objc private func showReleaseNotes() { releaseNotes.showAll() }

    @objc private func showMouseGestureSettings() {
        if mouseGestureSettingsWindow == nil {
            mouseGestureSettingsWindow = MouseGestureSettingsWindow(configuration: mouseGestureConfiguration) {
                [weak self] in self?.setMouseGestureConfiguration($0)
            }
        }
        mouseGestureSettingsWindow?.show()
    }
    @objc private func newTab() { activeController?.newTab() }
    @objc private func removeSelected() { activeController?.removeSelected() }
    @objc private func closeSelectedWindow() { activeController?.closeSelectedWindow() }
    @objc private func selectNextTab() { shortcutTarget()?.cycleTabs(1) }
    @objc private func selectPreviousTab() { shortcutTarget()?.cycleTabs(-1) }
    @objc private func selectPreviousUsedTab() { activeController?.selectPreviousUsedTab() }
    @objc private func sortTabsByApplicationName() { activeController?.sortTabsByApplicationName() }
    @objc private func sortTabsByWindowTitle() { activeController?.sortTabsByWindowTitle() }
    @objc private func searchWindows() { showWindowSearch(over: activeController) }

    private func windowSearchItems() -> [WindowSearchItem] {
        controllers.flatMap { controller in
            WindowSearchItem.entries(for: controller.session, workspaceName: controller.name) {
                [weak self, weak controller] id in
                guard let self, let controller, !controller.quitting,
                      controller.session.managedByID[id] != nil || controller.session.isPaneGroup(id) else { return }
                self.activation.show(id, in: controller)
            }
        }
    }

    private func showWindowSearch(over controller: WorkspaceController?) {
        guard let controller, !controller.quitting, controller.window.attachedSheet == nil,
              tabSearchPanel == nil else { return }
        let items = windowSearchItems()
        let expanded = isSettingEnabled(.expandedWindowSearch) && !controller.isRestoring
            ? controller.expandedWindowSearch : nil
        guard expanded != nil || !items.isEmpty else { return }
        let searchPanel = TabSearchPanel(items: items, expanded: expanded)
        tabSearchPanel = searchPanel
        searchPanel.present(on: controller.window) { [weak self] selected in
            self?.tabSearchPanel = nil
            selected?.select()
        }
    }
    @objc private func minimizeWorkspace() { activeController?.minimizeWorkspace() }
    @objc private func maximizeWorkspace() { activeController?.maximizeWorkspace() }
    @objc private func toggleSplit() { activeController?.toggleSplit() }
    @objc private func toggleStackedSplit() { activeController?.toggleStackedSplit() }

    @objc private func toggleAutoHideTabs() {
        guard let controller = activeController else { return }
        controller.setAutoHideTabs(!controller.autoHideTabs)
    }

    // MARK: Input monitoring

    private func handleShortcut(_ event: NSEvent) -> Bool {
        if let key = TabOverviewKey(event),
           let overview = allControllers.lazy.map(\.tabOverview).first(where: \.isVisible) {
            // The overview's key tap normally takes these keys before any monitor sees them.
            if !overview.capturesKeys { overview.handle(key) }
            return true
        }
        if event.type == .keyDown { allControllers.forEach { $0.dismissTabOverview() } }
        guard !ShortcutRecorderField.isCapturing else { return false }
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if let direction = WorkspaceShortcutContext.workspaceDirection(
            for: event, ownPID: ProcessInfo.processInfo.processIdentifier, frontPID: frontPID,
            managedPIDs: allControllers.reduce(into: Set<pid_t>()) { $0.formUnion($1.visiblePIDs) },
            previous: shortcutConfiguration.binding(for: .previousWorkspace),
            next: shortcutConfiguration.binding(for: .nextWorkspace)
        )
        {
            shortcutContext.reset()
            return activation.cycle(direction) != nil
        }
        let target =
            shortcutTarget(frontPID: frontPID)
        if let target,
           let direction = WorkspaceShortcutContext.paneDirection(
               for: event, ownPID: ProcessInfo.processInfo.processIdentifier,
               frontPID: frontPID, visiblePIDs: target.visiblePIDs,
               previous: shortcutConfiguration.binding(for: .previousPane),
               next: shortcutConfiguration.binding(for: .nextPane)
           ),
           target.activateAdjacentPane(direction) {
            shortcutContext.reset()
            return true
        }
        if let target, target.session.canSelectPreviousUsedTab,
           WorkspaceShortcutContext.previouslyUsedTab(
               for: event, ownPID: ProcessInfo.processInfo.processIdentifier, frontPID: frontPID,
               visiblePIDs: target.visiblePIDs,
               binding: shortcutConfiguration.binding(for: .previousUsedTab)
           ) {
            target.selectPreviousUsedTab()
            shortcutContext.reset()
            return true
        }
        if let target,
           let number = WorkspaceShortcutContext.numberedTab(
               for: event, ownPID: ProcessInfo.processInfo.processIdentifier, frontPID: frontPID,
               visiblePIDs: target.visiblePIDs, configuration: shortcutConfiguration
           ),
           target.selectTab(at: number - 1) {
            shortcutContext.reset()
            return true
        }
        guard let target,
              let direction = shortcutContext.direction(
                  for: event, ownPID: ProcessInfo.processInfo.processIdentifier,
                  frontPID: frontPID, visiblePIDs: target.visiblePIDs,
                  next: shortcutConfiguration.binding(for: .nextTab),
                  previous: shortcutConfiguration.binding(for: .previousTab)
              )
        else { return false }
        target.cycleTabs(direction)
        return true
    }

    private func shortcutTarget(
        frontPID: pid_t? = NSWorkspace.shared.frontmostApplication?.processIdentifier
    ) -> WorkspaceController? {
        // The same app can have a selected tab on each desktop. Start from the workspace the user is looking at.
        let controllers = allControllers
            .filter { $0.canHandleShortcut && $0.window.isVisible && $0.window.isOnActiveSpace }
        return controllers.first { $0.window.isKeyWindow }
            ?? controllers.first { controller in frontPID.map(controller.visiblePIDs.contains) == true }
            ?? controllers.first { $0.window.isMainWindow } ?? controllers.first
    }

    private func updateNumberedTabHints(for modifiers: NSEvent.ModifierFlags) {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let target = frontPID == ownPID ? allControllers
            .first { $0.window.isKeyWindow } : shortcutTarget(frontPID: frontPID)
        let show = WorkspaceShortcutContext.usesNumberedTabShortcuts(
            for: modifiers, ownPID: ownPID, frontPID: frontPID, visiblePIDs: target?.visiblePIDs ?? [],
            enabled: shortcutConfiguration.revealTabBarWithControlShift
        )
        let released = !modifiers.contains(.control) || !modifiers.contains(.shift)
        for controller in allControllers {
            controller.showsTabOverview = shortcutConfiguration.showTabOverview
            controller.tabOverviewDelay = shortcutConfiguration.tabOverviewDelay
            controller.setNumberedTabHintsVisible(
                show && controller === target && controller.window.attachedSheet == nil,
                choosingOverviewSelection: released
            )
        }
    }

    @objc private func workspaceKeyWindowChanged(_ notification: Notification) {
        updateNumberedTabHints(for: NSEvent.modifierFlags)
    }

    @objc private func frontApplicationChanged(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
            return
        }
        if app != .current, app.activationPolicy == .regular, let id = app.bundleIdentifier {
            RecentApplications().record(id)
        }
        shortcutContext.applicationDidActivate(app.processIdentifier)
        allControllers.forEach { $0.applicationDidBecomeFrontmost(app) }
        updateNumberedTabHints(for: NSEvent.modifierFlags)
    }

    private func refreshGlobalMonitor(force: Bool = false) {
        let trusted = WindowAccess.isTrusted
        guard force || monitorTrust != trusted || globalMonitor == nil else { return }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        monitorTrust = trusted
        // Like global monitors, the gesture tap is recreated after a session switch; it also needs Accessibility.
        if force { mouseGestures.stop() }
        mouseGestures.refresh()
        let mask: NSEvent.EventTypeMask =
            trusted
                ? [
                    .keyDown,
                    .flagsChanged,
                    .leftMouseDown,
                    .leftMouseDragged,
                    .leftMouseUp,
                    .rightMouseDown,
                    .rightMouseUp,
                    .otherMouseDown
                ]
                : [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self else { return }
            let point = NSEvent.mouseLocation
            switch event.type {
            case .leftMouseDown:
                self.beginLeftMousePress(reachedWindowDock: false)
                self.shortcutContext.reset()
                DispatchQueue.main.async { self.allControllers.forEach { $0.focusPane(at: point) } }
            case .leftMouseDragged:
                self.managedWindowFollowInput.updateLatestFrames(controllers: self.allControllers)
            case .rightMouseDown, .otherMouseDown:
                self.leftMousePress.cancel()
                self.shortcutContext.reset()
                self.cancelWindowDrag()
                self.allControllers.forEach { $0.cancelManagedWindowDrag() }
                if event.type == .rightMouseDown {
                    self.paneDividerRightClick.begin(at: point, controllers: self.allControllers)
                }
            case .rightMouseUp:
                self.paneDividerRightClick.end(at: point)
            case .leftMouseUp:
                self.finishLeftMousePress()
            case .keyDown:
                _ = self.handleShortcut(event)
            case .flagsChanged:
                self.updateNumberedTabHints(for: event.modifierFlags)
            default:
                break
            }
        }
        if globalMonitor == nil {
            activeController?.showNotice(.attention(L("キー・マウス監視を開始できませんでした。アクセシビリティ権限を確認し、WindowDock を起動し直してください。")))
            WindowAccess.logger.error("Could not install workspace input monitor")
        }
    }

    private func beginLeftMousePress(reachedWindowDock: Bool) {
        let point = NSEvent.mouseLocation
        if leftMousePress.begin(at: point) {
            allControllers.forEach { $0.finishManagedWindowDrag() }
        }
        guard managedWindowMoveAction == .follow else { return }
        managedWindowPress.begin(at: point, reachedWindowDock: reachedWindowDock, controllers: allControllers)
    }

    private func finishLeftMousePress() {
        guard let dragged = leftMousePress.end(at: NSEvent.mouseLocation) else { return }
        allControllers.forEach { $0.finishManagedWindowDrag() }
        if dragged, managedWindowMoveAction == .returnToPane {
            allControllers.forEach { $0.windowsChangedOutsideWorkspace() }
        }
    }

    @objc private func selectManagedWindowMoveAction(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let action = ManagedWindowMoveAction(rawValue: rawValue)
        else {
            WindowAccess.logger.error("Invalid managed window move action selection")
            return
        }
        UserDefaults.standard.set(action.rawValue, forKey: "managedWindowMoveAction")
        for controller in allControllers { controller.managedWindowMoveAction = action }
    }

    // MARK: Window drag and drop

    private func startWindowDragMonitoring() {
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollWindowDrag() }
        }
        dragTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func pollWindowDrag() {
        let point = NSEvent.mouseLocation
        let menuBarTarget = isSettingEnabled(.revealTabBarFromMenuBar)
            ? activation.menuBarRevealTarget(at: point) : nil
        let controllers = allControllers
        controllers.forEach { $0.updateAutoHiddenTabBar(at: point, hoveringMenuBar: $0 === menuBarTarget) }
        let tracking = controllers.filter(\.isTrackingManagedWindowDrag)
        var sampledWindows: [WindowServerWindow]?
        if !tracking.isEmpty, NSEvent.pressedMouseButtons & 1 != 0 {
            do {
                let windows = try WindowAccess.windowServerWindows()
                sampledWindows = windows
                managedWindowFollowInput.update(using: windows, controllers: tracking)
            } catch {
                tracking.forEach { $0.managedWindowDragSamplingFailed(error) }
            }
        }
        guard !tabTransfer.isActive else { return }
        guard !quitting else { return cancelWindowDrag() }
        if let sampledWindows {
            windowDrop.poll(sampledWindows: sampledWindows)
        } else if tracking.isEmpty {
            windowDrop.poll()
        }
    }

    private func cancelWindowDrag() {
        windowDrop.cancel()
    }

    // MARK: Application lifecycle

    func applicationDidBecomeActive(_ notification: Notification) {
        refreshGlobalMonitor()
        activation.applicationDidBecomeActive()
    }

    /// A Dock click brings back only the last used workspace; others are reachable from the Dock menu.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if controllers.isEmpty {
            addWorkspace()
        } else {
            activation.reopen()
        }
        return false
    }

    func applicationDidHide(_ notification: Notification) {
        allControllers.forEach { $0.applicationDidHide() }
    }

    func applicationDidUnhide(_ notification: Notification) {
        allControllers.forEach { $0.applicationDidUnhide() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        quitting = true
        controllers.forEach { $0.quitting = true }
        // A workspace still asking what to restore would overwrite its saved windows with none.
        let saved = controllers.filter { !$0.isRestoring }.map(savedWorkspace)
            .filter { !$0.windows.isEmpty || $0.autoGroupBundleIDs != nil }
        if !saved.isEmpty && !skipLayoutSave { SavedLayout.upsert(saved) }
        let failures = controllers.flatMap { $0.session.restoreAll() }
        if !failures.isEmpty {
            let alert = NSAlert()
            alert.messageText = L("一部のウィンドウを元に戻せませんでした")
            alert.informativeText = failures.joined(separator: "\n")
            alert.addButton(withTitle: L("終了"))
            alert.addButton(withTitle: L("戻って再試行"))
            if alert.runModal() == .alertSecondButtonReturn {
                quitting = false
                controllers.forEach { $0.quitting = false }
                return .terminateCancel
            }
        }
        timer?.invalidate()
        dragTimer?.invalidate()
        autoGrouping.stop()
        mouseGestures.stop()
        cancelWindowDrag()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        return .terminateNow
    }
}

/// Keeps Sparkle from replacing an app built with `build-app.sh` (without `VERSION`) with the latest release.
/// Local builds share the release's bundle identifier and preferences, so a saved "check / install automatically"
/// setting would otherwise let a background check download the release and install it over the local build.
/// Checking from the menu still works.
final class LocalBuildUpdatePolicy: NSObject, SPUUpdaterDelegate {
    static let infoKey = "WindowDockLocalBuild"

    private let isLocalBuild: Bool

    init(bundle: Bundle = .main) {
        isLocalBuild = bundle.object(forInfoDictionaryKey: Self.infoKey) as? Bool == true
    }

    func updater(_: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard isLocalBuild, updateCheck == .updatesInBackground else { return }
        throw NSError(domain: "WindowDock", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Local builds are not updated automatically.",
        ])
    }
}
