import AppKit
import WindowDockCore

@MainActor
enum WindowSessionSmoke {
    static func runApplicationLanguageSettingsChecks() -> [String] {
        let suite = "WindowDock.ApplicationLanguageSmoke.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            return ["application language fixture could not create isolated defaults"]
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ApplicationLanguageSettings(defaults: defaults)
        guard settings.choice == .system else { return ["application language did not default to system"] }
        settings.setChoice(.spanish)
        guard settings.choice == .spanish else { return ["application language did not load the saved choice"] }
        settings.setChoice(.system)
        guard settings.choice == .system, defaults.object(forKey: "applicationLanguage") == nil else {
            return ["system language choice was not persisted as the default"]
        }
        defaults.set("invalid", forKey: "applicationLanguage")
        guard settings.choice == .system else { return ["invalid application language did not fall back to system"] }
        guard Localization.resolve(choice: .english, preferredLanguages: ["ja-JP"]) == .en,
              Localization.resolve(choice: .japanese, preferredLanguages: ["en-US"]) == nil,
              Localization.resolve(choice: .system, preferredLanguages: ["zh-Hans-CN"]) == .zh
        else { return ["application language choice did not resolve over the system language"] }
        return []
    }

    /// While the workspace is moved or resized, every tab follows it at once, also those waiting behind, without
    /// WindowDock waiting for the apps: an app that doesn't answer in time must not stall the drag or a later realign.
    static func runWorkspaceFrameInteractionSyncChecks() -> [String] {
        var failures: [String] = []
        let (session, model) = fixture(registering: [0, 1, 2], windowCount: 3)
        let visible = Set(session.visibleWindows.compactMap { window in
            model.windows.firstIndex { CFEqual($0.element, window.candidate.element) }
        })
        guard visible.count == 1, let visibleIndex = visible.first else {
            return ["workspace frame sync fixture did not have one visible window"]
        }
        func settle(_ seconds: TimeInterval = 2, until done: () -> Bool) {
            let deadline = Date().addingTimeInterval(seconds)
            while !done(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        }
        let mainThreadWrites = LockedCounter()
        model.onSetFrame = { _, _ in if Thread.isMainThread { mainThreadWrites.increment() } }

        model.target.size.width += 40
        model.operations.removeAll()
        session.syncDuringWorkspaceFrameInteraction()
        settle { model.windows.allSatisfy { $0.frame == model.target } }
        let resized = Set(model.operations.compactMap { operation -> Int? in
            guard case let .resize(index) = operation else { return nil }
            return index
        })
        if resized != Set(model.windows.indices) || !model.windows.allSatisfy({ $0.frame == model.target }) {
            failures.append(
                "workspace frame interaction did not resize every tab with the workspace: resized \(resized.sorted())"
            )
        }
        if mainThreadWrites.value > 0 {
            failures.append("workspace frame interaction set \(mainThreadWrites.value) frames on the main thread")
        }
        if model.operations.contains(where: {
            if case .raise = $0 { return true }
            return false
        }) { failures.append("workspace frame interaction repeatedly raised managed windows") }

        model.target.origin.x += 30
        model.operations.removeAll()
        session.syncDuringWorkspaceFrameInteraction()
        settle { model.windows.allSatisfy { $0.frame == model.target } }
        let hidden = Set(model.windows.indices).subtracting(visible)
        let moved = Set(model.operations.compactMap { operation -> Int? in
            guard case let .move(index) = operation else { return nil }
            return index
        })
        if !hidden.isSubset(of: moved) || !model.windows.allSatisfy({ $0.frame == model.target }) {
            failures.append(
                "workspace frame move left hidden tabs behind: moved \(moved.sorted()), hidden \(hidden.sorted())"
            )
        }
        if model.operations.contains(where: {
            if case .resize = $0 { return true }
            return false
        }) { failures.append("workspace frame move resized tabs: \(model.operations)") }

        // The shown tab's app doesn't answer in time, as when it can't take a new window size.
        let stall: TimeInterval = 0.3
        model.onSetFrame = { index, _ in
            guard index == visibleIndex else { return }
            Thread.sleep(forTimeInterval: stall)
            throw WindowAccessError(operation: kAXSizeAttribute, code: .cannotComplete)
        }
        var longestStep: TimeInterval = 0
        for _ in 0 ..< 4 {
            model.target.size.width += 10
            let start = ProcessInfo.processInfo.systemUptime
            session.syncDuringWorkspaceFrameInteraction()
            longestStep = max(longestStep, ProcessInfo.processInfo.systemUptime - start)
        }
        if longestStep >= 0.1 {
            failures.append(
                "a workspace frame interaction step waited \(Int(longestStep * 1000)) ms for an app that didn't answer"
            )
        }
        settle { hidden.allSatisfy { model.windows[$0].frame == model.target } }
        if !hidden.allSatisfy({ model.windows[$0].frame == model.target }) {
            failures.append("an app that didn't answer for one tab kept the other tabs from following the workspace")
        }
        // Once the app was found not to answer, a realign doesn't wait for it again.
        settle(1) { false }
        let realignStart = ProcessInfo.processInfo.systemUptime
        session.realign()
        let realignTime = ProcessInfo.processInfo.systemUptime - realignStart
        if realignTime >= 0.1 {
            failures.append("a realign waited \(Int(realignTime * 1000)) ms for an app that didn't answer before")
        }
        // When the app answers again, its window is fitted into its pane and shown through it.
        model.onSetFrame = nil
        settle(4) {
            model.windows.allSatisfy { $0.frame == model.target }
                && session.visibleWindows.allSatisfy { session.alignedFrame(for: $0.id) == model.target }
        }
        if !model.windows.allSatisfy({ $0.frame == model.target })
            || !session.visibleWindows.allSatisfy({ session.alignedFrame(for: $0.id) == model.target })
            || model.paneFrames.isEmpty
        {
            failures.append(
                "an app answering again was not fitted into its pane: \(model.windows.map(\.frame)), "
                    + "panes \(model.paneFrames.count)"
            )
        }
        guard failures.isEmpty else { return failures }

        // An app that answered too late once, for a window already in its pane, is tried again in the background; once
        // it answers, its windows are raised again like those of any other app.
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            return ["late answer fixture needs the Dock as a second application"]
        }
        let (lateSession, lateModel) = fixture(registering: [], windowCount: 2)
        lateSession.add(WindowCandidate(element: lateModel.windows[0].element, application: dock, title: "Late"))
        lateSession.add(WindowCandidate(element: lateModel.windows[1].element, application: .current, title: "Other"))
        guard let lateID = lateSession.windows.first(where: { $0.candidate.title == "Late" })?.id,
              let otherID = lateSession.windows.first(where: { $0.candidate.title == "Other" })?.id
        else { return ["late answer fixture did not register its windows"] }
        lateSession.select(lateID)
        lateModel.onIsFullScreen = { index in
            if index == 0 { Thread.sleep(forTimeInterval: 0.25) }
        }
        lateSession.select(otherID)
        lateModel.onIsFullScreen = nil
        settle(1) { false }
        lateModel.operations.removeAll()
        lateSession.select(lateID)
        if !lateModel.operations.contains(.raise(0)) {
            failures.append("an app that answered too late once was never tried again: \(lateModel.operations)")
        }

        // A window moved outside WindowDock while its app is still being written to is put back once it is written.
        let (busySession, busyModel) = fixture(registering: [0, 1], windowCount: 2)
        guard let shownIndex = busyModel.windows.firstIndex(where: {
            CFEqual($0.element, busySession.visibleWindows[0].candidate.element)
        }) else { return ["busy app fixture could not find its visible window"] }
        let behindIndex = 1 - shownIndex
        busyModel.onSetFrame = { index, _ in
            if index == behindIndex { Thread.sleep(forTimeInterval: 0.4) }
        }
        busyModel.target.size.width += 40
        busySession.syncDuringWorkspaceFrameInteraction()
        settle { busyModel.windows[shownIndex].frame == busyModel.target }
        busyModel.windows[shownIndex].frame.origin.x += 60
        busySession.refitDisplacedWindows()
        busyModel.onSetFrame = nil
        settle { busyModel.windows.allSatisfy { $0.frame == busyModel.target } }
        if busyModel.windows[shownIndex].frame != busyModel.target {
            failures.append(
                "a window moved while its app was being written to was not put back into its pane: "
                    + "\(busyModel.windows[shownIndex].frame), pane \(busyModel.target)"
            )
        }
        guard failures.isEmpty else { return failures }

        let (slowSession, slowModel) = fixture(registering: [0], windowCount: 1)
        guard let slowIndex = slowModel.windows.firstIndex(where: {
            CFEqual($0.element, slowSession.visibleWindows[0].candidate.element)
        }) else { return ["slow resize fixture could not find its visible window"] }
        var minimumFitCalls = 0
        slowSession.fitMinimumSizes = { _ in
            minimumFitCalls += 1
            return false
        }
        let requestedWidth = slowModel.target.width + 40
        slowModel.windows[slowIndex].minimumSize.width = requestedWidth + 100
        slowModel.target.size.width = requestedWidth
        let start = ProcessInfo.processInfo.systemUptime
        slowSession.syncDuringWorkspaceFrameInteraction()
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        guard elapsed < 0.05 else {
            return ["workspace frame interaction sync waited \(Int(elapsed * 1000)) ms for a slow resize"]
        }
        guard minimumFitCalls == 0 else {
            return ["workspace frame interaction performed a blocking minimum-size fit"]
        }
        return []
    }

    static func runNewWorkspaceTabBarPositionSettingsChecks() -> [String] {
        let suite = "WindowDock.NewWorkspaceTabBarPositionSmoke.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            return ["new workspace tab bar position fixture could not create isolated defaults"]
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = NewWorkspaceTabBarPositionSettings(defaults: defaults)
        guard settings.position == .top else {
            return ["new workspace tab bar position did not default to the top"]
        }
        settings.setPosition(.left)
        guard settings.position == .left else {
            return ["new workspace tab bar position did not load the saved position"]
        }
        defaults.set("invalid", forKey: "newWorkspaceTabBarPosition")
        guard settings.position == .top else {
            return ["new workspace tab bar position did not reject an invalid value"]
        }
        return []
    }

    private enum Operation: Equatable {
        case resize(Int)
        case move(Int)
        case minimize(Int, Bool)
        case raise(Int)
    }

    private struct InjectedFailure: LocalizedError {
        var errorDescription: String? { "Injected window operation failure" }
    }

    private final class LockedCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }
    }

    private final class WindowState {
        let element: AXUIElement
        let originalFrame: CGRect
        let originallyMinimized: Bool
        var frame: CGRect
        var minimized: Bool
        var minimumSize = CGSize.zero
        var sizeIncrement = CGSize.zero
        /// In native full screen, the window ignores frame changes.
        var fullScreen = false

        init(index: Int) {
            // These handles only identify simulated windows; the client intercepts every operation.
            element = AXUIElementCreateApplication(pid_t(900_000 + index))
            originalFrame = CGRect(x: 40 + index * 20, y: 80, width: 500, height: 400)
            originallyMinimized = index == 2
            frame = originalFrame
            minimized = originallyMinimized
        }
    }

    private final class Model {
        let windows: [WindowState]
        var target = CGRect(x: 200, y: 160, width: 900, height: 600)
        // Frames can also be set from WindowDock's background writer.
        private let lock = NSLock()
        private var recordedOperations: [Operation] = []
        private var setFrameHook: ((Int, CGRect) throws -> Void)?
        private var isFullScreenHook: ((Int) -> Void)?
        var operations: [Operation] {
            get { lock.withLock { recordedOperations } }
            set { lock.withLock { recordedOperations = newValue } }
        }
        var onMove: (() -> Void)?
        /// Called before a window's frame is set, with its index and the new frame; throwing fails the request.
        var onSetFrame: ((Int, CGRect) throws -> Void)? {
            get { lock.withLock { setFrameHook } }
            set { lock.withLock { setFrameHook = newValue } }
        }
        /// Called before a window's full-screen state is read, with its index, e.g. to make its app answer late.
        var onIsFullScreen: ((Int) -> Void)? {
            get { lock.withLock { isFullScreenHook } }
            set { lock.withLock { isFullScreenHook = newValue } }
        }
        var failedMoves: Set<Int> = []
        var failedMinimizations: Set<Int> = []
        var failedRegistrations: Set<Int> = []
        var failedFocuses: Set<Int> = []
        var closeRequests: [Int] = []
        var onClose: ((Int) throws -> Void)?
        var focusedWindows: [Int] = []
        /// Windows asked to leave full screen, by index.
        var fullScreenExits: [Int] = []
        var probeErrors: [Int: AXError] = [:]
        /// Windows whose app has closed them: every read fails as for a stale AX element.
        var closedWindows: Set<Int> = []
        /// Windows whose app is too busy to answer frame reads, e.g. while one is carried to another desktop.
        var busyWindows: Set<Int> = []
        var closedFrameReads = 0
        var titles: [Int: String] = [:]
        /// The windows that their app lists, by index.
        var listedWindows: [Int] = []
        var changeCount = 0
        var notices: [WorkspaceNotice] = []
        var presentedFrames: [CGRect?] = []
        var paneFrames: [UUID: CGRect] = [:]
        var rightTarget = CGRect(x: 650, y: 160, width: 450, height: 600)
        var gridTargets: [Int: CGRect]?

        init(windowCount: Int = 4) {
            windows = (0 ..< windowCount).map(WindowState.init)
        }

        func index(of element: AXUIElement) throws -> Int {
            guard let index = windows.firstIndex(where: { CFEqual($0.element, element) }) else {
                throw InjectedFailure()
            }
            return index
        }

        func record(_ operation: Operation) {
            lock.withLock { recordedOperations.append(operation) }
        }
    }

    private static func access(for model: Model) -> WindowAccessClient {
        var access = WindowAccessClient()
        access.spaceSnapshot = { _ in WindowSpaceSnapshot(windows: [:], shown: []) }
        access.requireWritable = { element, _ in
            let index = try model.index(of: element)
            if model.failedRegistrations.contains(index) { throw InjectedFailure() }
        }
        func open(_ element: AXUIElement, reading attribute: String) throws -> Int {
            let index = try model.index(of: element)
            if model.busyWindows.contains(index) {
                throw WindowAccessError(operation: attribute, code: .cannotComplete)
            }
            guard model.closedWindows.contains(index) else { return index }
            if attribute == kAXPositionAttribute { model.closedFrameReads += 1 }
            throw WindowAccessError(operation: attribute, code: .invalidUIElement)
        }
        access.frame = { element in model.windows[try open(element, reading: kAXPositionAttribute)].frame }
        access.isMinimized = { element in model.windows[try open(element, reading: kAXMinimizedAttribute)].minimized }
        access.setFrame = { element, frame in
            let index = try model.index(of: element)
            try model.onSetFrame?(index, frame)
            model.record(.resize(index))
            guard !model.windows[index].fullScreen else { return }
            model.windows[index].frame = frame
            model.windows[index].frame.size.width = max(frame.width, model.windows[index].minimumSize.width)
            model.windows[index].frame.size.height = max(frame.height, model.windows[index].minimumSize.height)
            let increment = model.windows[index].sizeIncrement
            if increment.width > 0 {
                model.windows[index].frame.size.width =
                    ceil(model.windows[index].frame.width / increment.width) * increment.width
            }
            if increment.height > 0 {
                model.windows[index].frame.size.height =
                    ceil(model.windows[index].frame.height / increment.height) * increment.height
            }
        }
        access.setPosition = { element, position in
            let index = try model.index(of: element)
            model.onMove?()
            if model.failedMoves.contains(index) { throw InjectedFailure() }
            model.record(.move(index))
            guard !model.windows[index].fullScreen else { return }
            model.windows[index].frame.origin = position
        }
        access.isFullScreen = { element in
            guard let index = try? model.index(of: element) else { return false }
            model.onIsFullScreen?(index)
            return model.windows[index].fullScreen
        }
        // Leaving full screen animates; a check ends it by clearing `fullScreen`.
        access.setFullScreen = { element, fullScreen in
            let index = try model.index(of: element)
            if !fullScreen { model.fullScreenExits.append(index) }
        }
        access.minimize = { element, minimized in
            let index = try model.index(of: element)
            if model.failedMinimizations.contains(index) { throw InjectedFailure() }
            guard model.windows[index].minimized != minimized else { return false }
            model.record(.minimize(index, minimized))
            model.windows[index].minimized = minimized
            return true
        }
        access.raise = { element in model.record(.raise(try model.index(of: element))) }
        access.close = { element in
            let index = try model.index(of: element)
            model.closeRequests.append(index)
            try model.onClose?(index)
        }
        access.windowID = { element in (try? model.index(of: element)).map { CGWindowID($0 + 1) } }
        access.windowElements = { _ in model.listedWindows.map { model.windows[$0].element } }
        access.focus = { element, _ in
            let index = try model.index(of: element)
            if model.failedFocuses.contains(index) { throw InjectedFailure() }
            model.focusedWindows.append(index)
        }
        access.probe = { element in
            guard let index = try? model.index(of: element), !model.closedWindows.contains(index) else {
                return WindowProbeResult(error: .invalidUIElement, title: nil)
            }
            let error = model.probeErrors[index] ?? .success
            let title =
                [.success, .noValue, .attributeUnsupported].contains(error)
                    ? model.titles[index] ?? "Test \(index)"
                    : nil
            return WindowProbeResult(error: error, title: title)
        }
        access.applicationWindows = { _ in
            model.listedWindows.map {
                WindowCandidate(element: model.windows[$0].element, application: .current, title: "Live \($0)")
            }
        }
        return access
    }

    private static func fixture(
        registering indexes: [Int] = [0, 1, 2], windowCount: Int = 4,
        sharedModel: Model? = nil
    ) -> (WindowSession, Model) {
        let model = sharedModel ?? Model(windowCount: windowCount)
        let session = WindowSession(access: access(for: model))
        session.targetFrame = { model.target }
        session.secondaryTargetFrame = { model.rightTarget }
        session.targetFrames = { model.gridTargets ?? [0: model.target, 1: model.rightTarget] }
        session.onMessage = { model.notices.append($0) }
        session.onConstraintWarningCleared = { text in
            if model.notices.last?.text == text { model.notices.append(.information("Recovered")) }
        }
        session.onPresentedFrame = { model.presentedFrames.append($0) }
        session.onPresentedFrames = { model.paneFrames = $0 }
        session.onChange = { model.changeCount += 1 }
        for index in indexes {
            session.add(
                WindowCandidate(
                    element: model.windows[index].element,
                    application: .current,
                    title: "Test \(index)"
                )
            )
        }
        model.operations.removeAll()
        model.changeCount = 0
        return (session, model)
    }

    static func runSameAppTabOrderChecks() -> [String] {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            return ["same-app ordering fixture needs the Dock as a second application"]
        }
        let model = Model(windowCount: 11)
        let (session, _) = fixture(registering: [], sharedModel: model)
        let candidates = model.windows.indices.map {
            WindowCandidate(element: model.windows[$0].element,
                            application: $0.isMultiple(of: 2) || $0 == 7 ? .current : dock, title: "Tab \($0)")
        }
        session.add(Array(candidates.prefix(5)))
        let ids = session.tabIDs
        let selected = session.selectedID
        let cells = session.cells
        var failures: [String] = []
        if session.windows.map(\.candidate.title) != (0 ..< 5).map({ "Tab \($0)" }) {
            failures.append("same-app ordering changed the default manual tab order")
        }
        var observed: [UUID] = []
        session.onChange = { [weak session] in observed = session?.tabIDs ?? [] }
        defer { session.onChange = nil }
        session.keepsSameAppTabsTogether = true
        if session.tabIDs != [ids[0], ids[2], ids[4], ids[1], ids[3]] || observed != session.tabIDs
            || session.selectedID != selected || session.cells != cells {
            failures.append("enabling same-app ordering did not normalize before notifying without changing selection")
        }
        session.reorderTabEntries([ids[1], ids[0], ids[3], ids[2], ids[4]])
        if session.tabIDs != [ids[1], ids[3], ids[0], ids[2], ids[4]] {
            failures.append("reordering did not collect tabs beside the new leftmost application tab")
        }
        session.reorderTabEntries([ids[4], ids[1], ids[3], ids[0], ids[2]])
        if session.tabIDs != [ids[4], ids[0], ids[2], ids[1], ids[3]] {
            failures.append("moving a tab ahead of its app did not make it the group's first tab")
        }
        session.keepsSameAppTabsTogether = false
        session.reorderTabEntries(ids)
        if session.tabIDs != ids { failures.append("disabling same-app ordering did not restore manual reordering") }
        session.keepsSameAppTabsTogether = true
        do {
            guard let background = try session.addInBackground(candidates[5]) else {
                return failures + ["could not add the background ordering fixture"]
            }
            if session.tabIDs != [ids[0], ids[2], ids[4], ids[1], ids[3], background]
                || session.selectedID != selected {
                failures.append("a background addition was not grouped without changing selection")
            }
            session.add(candidates[6], at: session.tabIDs.count)
            guard let added = session.windows.first(where: { $0.candidate.isSameWindow(as: candidates[6]) })?.id else {
                return failures + ["could not add the explicitly positioned ordering fixture"]
            }
            if session.tabIDs != [ids[0], ids[2], ids[4], added, ids[1], ids[3], background] {
                failures.append("an explicitly positioned new tab was not collected beside its application")
            }
            let page = UUID()
            session.newTab(id: page)
            if session.tabIDs.last != page { failures.append("an empty tab was grouped with an application") }
            if !session.fillStartPage(page, with: [candidates[7]])
                || session.tabIDs != [ids[0], ids[2], ids[4], added, page, ids[1], ids[3], background] {
                failures.append("filling a start page did not move it into its application's group")
            }
            let (destination, _) = fixture(registering: [], sharedModel: model)
            destination.keepsSameAppTabsTogether = true
            destination.add(Array(candidates[8...]))
            let destinationIDs = [8, 9, 10].map { index in
                destination.windows.first { $0.candidate.isSameWindow(as: candidates[index]) }!.id
            }
            if !session.transferWindow(ids[3], to: destination, at: 0)
                || destination.tabIDs != [ids[3], destinationIDs[1], destinationIDs[0], destinationIDs[2]]
                || session.tabIDs != [ids[0], ids[2], ids[4], added, page, ids[1], background] {
                failures.append("a transferred tab did not regroup both workspaces around their leftmost tabs")
            }
            destination.setTabPinned(true, for: destinationIDs[2])
            if destination.tabIDs != [destinationIDs[2], ids[3], destinationIDs[1], destinationIDs[0]] {
                failures.append("same-app ordering pulled an unpinned tab into the pinned section")
            }
            if session.absorbWindows(from: destination) != 4 || !destination.tabIDs.isEmpty
                || session.tabIDs != [
                    destinationIDs[2], ids[0], ids[2], ids[4], added, page, destinationIDs[0],
                    ids[1], background, ids[3], destinationIDs[1],
                ] {
                failures.append("merging workspaces did not preserve pinned tabs and stable application groups")
            }
        } catch {
            failures.append("same-app ordering fixture failed: \(error)")
        }
        let groupModel = Model(windowCount: 5)
        let (grouped, _) = fixture(registering: [], sharedModel: groupModel)
        grouped.add(groupModel.windows.indices.map {
            WindowCandidate(element: groupModel.windows[$0].element,
                            application: $0.isMultiple(of: 2) ? .current : dock, title: "Grouped \($0)")
        })
        let members = grouped.tabIDs
        grouped.keepsSameAppTabsTogether = true
        grouped.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        grouped.moveWindow(members[0], toCell: 0)
        grouped.moveWindow(members[2], toCell: 1)
        guard let group = grouped.combineVisiblePanes() else {
            return failures + ["could not combine the same-app ordering fixture"]
        }
        grouped.reorderTabEntries([members[1], group, members[3], members[4]])
        if grouped.tabEntries != [members[1], members[3], group, members[4]]
            || grouped.groupMembers(group) != [members[0], members[2]] {
            failures.append("a single-app combined tab was split or not kept beside its application's tabs")
        }
        grouped.ungroup(group)
        if grouped.tabIDs != [members[1], members[3], members[0], members[2], members[4]] {
            failures.append("ungrouping did not keep the resulting window tabs with their application")
        }
        grouped.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        grouped.moveWindow(members[0], toCell: 0)
        grouped.moveWindow(members[1], toCell: 1)
        guard let mixed = grouped.combineVisiblePanes() else {
            return failures + ["could not combine the mixed-app ordering fixture"]
        }
        grouped.reorderTabEntries([members[2], mixed, members[3], members[4]])
        if grouped.tabEntries != [members[2], members[4], mixed, members[3]]
            || grouped.groupMembers(mixed) != [members[0], members[1]] {
            failures.append("same-app ordering split a combined tab containing different applications")
        }
        return failures + checkGroupedIconDrag(otherApp: dock) + checkGroupedIconMouseDrag(otherApp: dock)
    }

    /// Drags grouped app icons with queued mouse events, through the tab button's own tracking and the tab transfer,
    /// after hovering the icon so its window chooser is open as it is for a user.
    private static func checkGroupedIconMouseDrag(otherApp: NSRunningApplication) -> [String] {
        let model = Model(windowCount: 3)
        let controller = WorkspaceController(name: "App icon mouse drag", access: access(for: model))
        let transfer = WorkspaceTabTransfer { [controller] }
        transfer.attach(controller)
        defer {
            transfer.clear()
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        guard let chrome = controller.window.contentView as? WorkspaceChromeView,
              let screen = NSScreen.screens.first, let visible = NSScreen.main?.visibleFrame
        else { return ["app icon mouse drag fixture could not find its tab bar or screen"] }
        func settle(_ seconds: TimeInterval = 0.3) {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.02),
                                               inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
            }
        }
        let session = controller.session
        controller.window.level = .floating
        controller.window.setFrame(NSRect(x: visible.minX + 60, y: visible.minY + 60, width: 800, height: 500),
                                   display: true)
        controller.window.orderFrontRegardless()
        session.add(model.windows.indices.map {
            WindowCandidate(element: model.windows[$0].element, application: $0 == 2 ? otherApp : .current,
                            title: "Window \($0)")
        })
        let ids = session.tabIDs
        session.keepsSameAppTabsTogether = true
        controller.setGroupsTabsByApp(true)
        session.select(ids[1])
        settle()
        func icon(for id: UUID) -> WorkspaceTabGroup? {
            chrome.layoutSubtreeIfNeeded()
            return chrome.tabs.arrangedSubviews.lazy.filter { !$0.isHidden }.compactMap { $0 as? WorkspaceTabGroup }
                .first { ($0.arrangedSubviews.first as? WorkspaceTabButton).map { session.tabEntries[$0.tag] } == id }
        }
        func screenPoint(_ view: NSView, x: CGFloat? = nil) -> NSPoint {
            let local = NSPoint(x: x ?? view.bounds.midX, y: view.bounds.midY)
            return view.window!.convertPoint(toScreen: view.convert(local, to: nil))
        }
        // The chooser closes once the pointer has left both it and the icon, so keep the pointer on the icon.
        var pointer = NSPoint.zero
        chrome.tabPointerLocation = { pointer }
        func hover(_ group: WorkspaceTabGroup) {
            guard let button = group.arrangedSubviews.first as? WorkspaceTabButton, let window = button.window
            else { return }
            pointer = screenPoint(button)
            if let entered = NSEvent.enterExitEvent(
                with: .mouseEntered, location: button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY),
                                                              to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
            ) {
                group.mouseEntered(with: entered)
            }
            settle(0.15)
        }
        func chooserButton(for id: UUID) -> WorkspaceTabButton? {
            func find(_ view: NSView) -> WorkspaceTabButton? {
                if let button = view as? WorkspaceTabButton, button.chrome == nil,
                   button.cell?.representedObject as? UUID == id { return button }
                return view.subviews.lazy.compactMap(find).first
            }
            return NSApp.windows.lazy.filter(\.isVisible).compactMap { window in
                (window.contentView?.superview ?? window.contentView).flatMap(find)
            }.first
        }
        func mouseDrag(_ group: WorkspaceTabGroup, to end: NSPoint) -> String? {
            guard let button = group.arrangedSubviews.first as? WorkspaceTabButton else { return "no icon button" }
            hover(group)
            return mouseDrag(button, to: end)
        }
        func mouseDrag(_ button: WorkspaceTabButton, to end: NSPoint) -> String? {
            guard let window = button.window, let content = window.contentView?.superview ?? window.contentView
            else { return "the dragged button is not in a window" }
            let startInWindow = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            let start = window.convertPoint(toScreen: startInWindow)
            guard content.hitTest(content.convert(startInWindow, from: nil)) === button
            else { return "the dragged button was not under its own center" }
            let steps = 8
            let points = (1 ... steps).map { step in
                NSPoint(x: start.x + (end.x - start.x) * CGFloat(step) / CGFloat(steps),
                        y: start.y + (end.y - start.y) * CGFloat(step) / CGFloat(steps))
            }
            let queued = (points.map { (CGEventType.leftMouseDragged, $0) } + [(.leftMouseUp, end)]).compactMap {
                CGEvent(mouseEventSource: nil, mouseType: $0.0,
                        mouseCursorPosition: CGPoint(x: $0.1.x, y: screen.frame.maxY - $0.1.y), mouseButton: .left)
                    .flatMap { NSEvent(cgEvent: $0) }
            }
            guard queued.count == steps + 1,
                  let down = NSEvent.mouseEvent(
                      with: .leftMouseDown, location: startInWindow, modifierFlags: [],
                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                      context: nil, eventNumber: 1, clickCount: 1, pressure: 1
                  )
            else { return "could not create mouse events" }
            queued.forEach { NSApp.postEvent($0, atStart: false) }
            window.sendEvent(down)
            settle()
            return nil
        }
        var failures: [String] = []
        for autoHide in [false, true] {
            let label = autoHide ? "auto-hidden tab bar" : "tab bar"
            session.reorderTabEntries(ids)
            session.setGrid(WorkspaceGridSize(columns: 1, rows: 1))
            session.select(ids[1])
            controller.setAutoHideTabs(autoHide)
            if autoHide { controller.revealAutoHiddenTabBarTemporarily() }
            settle()
            guard let appIcon = icon(for: ids[1]), let otherIcon = icon(for: ids[2]) else {
                failures.append("\(label): app icon mouse drag fixture did not show one icon per app")
                continue
            }
            if let error = mouseDrag(appIcon, to: screenPoint(otherIcon, x: otherIcon.bounds.maxX - 2)) {
                failures.append("\(label): app icon mouse drag: \(error)")
            } else if session.tabIDs != [ids[2], ids[0], ids[1]] {
                failures.append("\(label): dragging a grouped app icon with the mouse did not reorder the tab bar: "
                    + "\(session.tabIDs.compactMap(ids.firstIndex(of:)))")
            }
            session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
            session.select(ids[1])
            if autoHide { controller.revealAutoHiddenTabBarTemporarily() }
            settle()
            guard let paneIcon = icon(for: ids[2]), chrome.gridAreas.count == 2 else {
                failures.append("\(label): app icon pane drop fixture did not split")
                continue
            }
            let pane = chrome.gridAreas[1]
            let paneCenter = controller.window.convertPoint(
                toScreen: pane.convert(NSPoint(x: pane.bounds.midX, y: pane.bounds.midY), to: nil)
            )
            if let error = mouseDrag(paneIcon, to: paneCenter) {
                failures.append("\(label): app icon pane drop: \(error)")
            } else if session.cells.count != 2 || session.cells[1] != ids[2] {
                failures.append("\(label): dropping a grouped app icon on a pane did not show its window there: "
                    + "\(session.cells.map { $0.flatMap(ids.firstIndex(of:)) })")
            }
            if autoHide { controller.revealAutoHiddenTabBarTemporarily() }
            settle()
            guard let appGroup = icon(for: ids[0]) ?? icon(for: ids[1]),
                  let appButton = appGroup.arrangedSubviews.first as? WorkspaceTabButton
            else {
                failures.append("\(label): window list fixture did not show the app's icon")
                continue
            }
            let listed = session.tabEntries[appButton.tag] == ids[0] ? ids[1] : ids[0]
            hover(appGroup)
            guard let choice = chooserButton(for: listed) else {
                failures.append("\(label): hovering a grouped app icon did not list its windows")
                continue
            }
            if let error = mouseDrag(choice, to: paneCenter) {
                failures.append("\(label): window list pane drop: \(error)")
            } else if session.cells.count != 2 || session.cells[1] != listed {
                failures.append("\(label): dropping a window from its app icon's list on a pane did not show it there: "
                    + "\(session.cells.map { $0.flatMap(ids.firstIndex(of:)) })")
            } else if chrome.isAppTabChooserShown {
                failures.append("\(label): the app icon's window list stayed open after dragging a window out of it")
            }
        }
        if let appGroup = icon(for: ids[0]) ?? icon(for: ids[1]) {
            controller.revealAutoHiddenTabBarTemporarily()
            settle()
            hover(appGroup)
            let frame = controller.window.frame
            if let choice = chooserButton(for: ids[0]) {
                if let error = mouseDrag(choice, to: NSPoint(x: frame.maxX + 80, y: frame.midY)) {
                    failures.append("window list outside drop: \(error)")
                } else if session.tabIDs.contains(ids[0]) {
                    failures.append("a window dropped outside the workspace from its app icon's list stayed in it")
                }
            } else {
                failures.append("hovering a grouped app icon did not list its windows for an outside drop")
            }
        }
        return failures
    }

    private static func checkGroupedIconDrag(otherApp: NSRunningApplication) -> [String] {
        let model = Model(windowCount: 5)
        let controller = WorkspaceController(name: "App icon reorder", access: access(for: model))
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        guard let chrome = controller.window.contentView as? WorkspaceChromeView else {
            return ["app icon reorder fixture could not find its tab bar"]
        }
        let session = controller.session
        controller.window.orderFrontRegardless()
        let candidates = model.windows.indices.map {
            WindowCandidate(element: model.windows[$0].element, application: $0 == 2 ? otherApp : .current,
                            title: "Window \($0)")
        }
        session.add(Array(candidates.prefix(3)))
        let ids = session.tabIDs
        session.keepsSameAppTabsTogether = true
        controller.setGroupsTabsByApp(true)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("app-reorder", forType: workspaceTabDragType)
        func drag(_ id: UUID, past targetID: UUID, toRight: Bool) -> Bool {
            chrome.layoutSubtreeIfNeeded()
            let buttons = chrome.tabs.arrangedSubviews.filter { !$0.isHidden }.compactMap {
                ($0 as? WorkspaceTabGroup)?.arrangedSubviews.first as? WorkspaceTabButton
            }
            guard let source = buttons.first(where: { session.tabEntries[$0.tag] == id }),
                  let target = buttons.first(where: { session.tabEntries[$0.tag] == targetID })?.superview
            else { return false }
            let x = toRight ? target.bounds.maxX - 2 : target.bounds.minX + 2
            let point = controller.window.convertPoint(toScreen: target.convert(NSPoint(x: x, y: target.bounds.midY),
                                                                                to: nil))
            chrome.beginTabDrag(source: source, token: "app-reorder")
            return chrome.performTabReorder(pasteboard: board, source: source, screenPoint: point)
        }
        session.select(ids[1])
        guard drag(ids[1], past: ids[2], toRight: true), session.tabIDs == [ids[2], ids[0], ids[1]] else {
            return ["dragging a multi-window app icon right did not move its windows together: "
                + "\(session.tabIDs.compactMap(ids.firstIndex(of:)))"]
        }
        session.select(ids[0])
        guard drag(ids[0], past: ids[2], toRight: false), session.tabIDs == ids else {
            return ["dragging the same app icon back after switching its window did not restore its position: "
                + "\(session.tabIDs.compactMap(ids.firstIndex(of:)))"]
        }
        session.add(Array(candidates.suffix(2)))
        let members = session.tabIDs.filter { !ids.contains($0) }
        guard members.count == 2 else { return ["app icon reorder fixture could not add its combined windows"] }
        session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        for (cell, id) in members.enumerated() { session.moveWindow(id, toCell: cell) }
        guard let combined = session.combineVisiblePanes() else { return ["could not combine the two extra windows"] }
        session.reorderTabEntries([combined] + ids)
        session.select(ids[1])
        guard drag(ids[1], past: ids[2], toRight: true),
              session.tabEntries == [combined, ids[2], ids[0], ids[1]], session.groupMembers(combined) == members
        else { return ["a separate combined tab of the same app pulled its dragged icon back"] }
        return []
    }

    static func runNestedPaneChecks() -> [String] {
        var failures: [String] = []
        let (session, model) = fixture(registering: [0, 1, 2, 3])
        session.targetFrames = { [weak session] in
            guard let frames = session?.paneLayout.geometry(in: model.target)?.panes else { return [:] }
            return Dictionary(uniqueKeysWithValues: frames.enumerated().map { ($0.offset, $0.element) })
        }
        let ids = session.windows.map(\.id)
        session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        session.moveWindow(ids[0], toCell: 0)
        session.moveWindow(ids[1], toCell: 1)
        let leftFrame = model.windows[0].frame
        session.splitPane(at: 1, axis: .vertical)
        if session.cells != [ids[0], ids[1], ids[2]] || session.selectedID != ids[1] || session.windows.map(\.id) != ids
            || model.windows[0].frame != leftFrame
        {
            failures.append("splitting the right pane changed the left pane, selection, or registered tabs")
        }
        session.select(ids[1], activate: true)
        session.closePane(at: 1)
        // A focus notification reads the app's current focused window after the close.
        if let focused = model.focusedWindows.last {
            session.observeFocusedWindow(model.windows[focused].element)
        }
        if session.cells != [ids[0], ids[2]] || session.selectedID != ids[2] || session.windows.map(\.id) != ids
            || model.windows[1].frame == model.windows[1].originalFrame
        {
            failures.append("closing a nested pane released its tab or failed to retain the sibling and other panes")
        }
        if model.focusedWindows.last != 2 || Set(model.paneFrames.keys) != [ids[0], ids[2]] {
            failures.append("the focused and presented windows did not match the surviving panes after close")
        }
        session.splitPane(at: 0, axis: .vertical)
        if session.cells != [ids[0], ids[1], ids[2]] || session.activeCell != 2 {
            failures.append("splitting before the active pane did not reindex it or reuse a hidden tab")
        }
        let (destination, _) = fixture(registering: [], sharedModel: model)
        destination.splitPane(at: 0, axis: .vertical)
        if !session.transferWindow(ids[3], to: destination, cell: 1) || destination.cells != [nil, ids[3]]
            || destination.customLayout == nil || session.cells != [ids[0], ids[1], ids[2]]
        {
            failures.append("transferring a hidden tab to a nested pane changed the other visible panes")
        }
        session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        if session.customLayout != nil || session.cells.count != 2 || session.selectedID != ids[2]
            || session.windows.map(\.id) != [ids[0], ids[1], ids[2]]
        {
            failures.append("returning to the same grid preset lost the selected tab or kept the custom tree")
        }
        let (empty, _) = fixture(registering: [], sharedModel: model)
        empty.splitPane(at: 0, axis: .horizontal)
        empty.splitPane(at: 1, axis: .vertical)
        empty.targetFrames = { [weak empty] in
            guard let frames = empty?.paneLayout.geometry(in: model.target)?.panes else { return [:] }
            return Dictionary(uniqueKeysWithValues: frames.enumerated().map { ($0.offset, $0.element) })
        }
        empty.add(WindowCandidate(element: model.windows[0].element, application: .current, title: "Empty panes"))
        guard let added = empty.selectedID else { return failures + ["adding a window to a nested layout failed"] }
        if empty.cells.count != 3 || !empty.remove(added) || empty.cells != [nil, nil, nil] || empty.customLayout == nil
        {
            failures.append("adding or releasing the only window collapsed intentionally empty nested panes")
        }
        let before = session.cells
        model.notices.removeAll()
        session.splitPane(at: 99, axis: .horizontal)
        if session.cells != before || model.notices.last?.needsAttention != true {
            failures.append("an invalid pane split mutated the session or failed without a notice")
        }

        let (pages, pageModel) = fixture(registering: [0])
        pages.setSplit(true)
        pages.activateCell(1)
        pages.newTab()
        let page = pages.selectedID
        pages.select(pages.windows[0].id, activate: true)
        var pageFocused = false
        pages.onFocusStartPage = { pageFocused = true }
        pages.closePane(at: 0)
        if !pageFocused || pages.selectedID != page || !pageModel.paneFrames.isEmpty {
            failures.append("closing the window pane did not bring the surviving start page to the front")
        }
        return failures
    }

    static func runPanePinChecks() -> [String] {
        var failures: [String] = []
        let (session, _) = fixture(registering: Array(0 ..< 5), windowCount: 5)
        session.setGrid(WorkspaceGridSize(columns: 3, rows: 1))
        func nextTab(in cell: Int) -> UUID? {
            let candidates = session.windows.filter { window in
                guard let index = session.cellIndex(for: window.id) else { return true }
                return index == cell
            }
            guard candidates.count > 1 else { return nil }
            let current = candidates.firstIndex { session.cellIndex(for: $0.id) == cell } ?? -1
            return candidates[(current + 1) % candidates.count].id
        }
        let pinnedWindow = session.cells[0]
        let otherWindow = session.cells[1]
        let firstCycleTarget = nextTab(in: 2)
        session.activateCell(2)
        session.setPanePinned(true, at: 0)
        session.activateCell(0)
        session.cycle(1)
        if session.cells[0] != pinnedWindow || session.cells[1] != otherWindow || session.cells[2] != firstCycleTarget
            || session.activeCell != 2 || session.tabSwitchCell != 2
        {
            failures.append("cycling from a pinned pane did not replace the last unpinned pane")
        }

        let secondCycleTarget = nextTab(in: 1)
        session.setPanePinned(true, at: 2)
        session.cycle(1)
        if session.cells[0] != pinnedWindow || session.cells[1] != secondCycleTarget || session.pinnedCells != [0, 2] {
            failures.append("cycling with three panes changed a pinned pane or failed to choose an unpinned target")
        }
        session.setPanePinned(true, at: 1)
        let allPinned = session.cells
        session.cycle(1)
        if session.cells != allPinned || session.tabSwitchCell != nil {
            failures.append("cycling changed a pane when every pane was pinned")
        }

        let (flash, _) = fixture(registering: [0, 1, 2])
        flash.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        flash.setPanePinned(true, at: 0)
        guard let flashPinned = flash.cells[0],
              let hiddenTab = flash.windows.first(where: { flash.cellIndex(for: $0.id) == nil })
        else {
            return failures + ["the pinned-pane flash fixture had no hidden tab"]
        }
        var emissions: [[UUID: CGRect]] = []
        let previousHandler = flash.onPresentedFrames
        flash.onPresentedFrames = { frames in
            emissions.append(frames)
            previousHandler?(frames)
        }
        flash.select(hiddenTab.id)
        if emissions.contains(where: { $0[flashPinned] == nil }) {
            failures.append("selecting a tab briefly stopped showing the pinned pane")
        }

        let (reflow, _) = fixture(registering: [0, 1])
        reflow.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        reflow.setPanePinned(true, at: 1)
        reflow.splitPane(at: 0, axis: .vertical)
        if reflow.pinnedCells != [2] {
            failures.append("splitting before a pinned pane did not remap its index")
        }
        reflow.closePane(at: 0)
        if reflow.pinnedCells != [1] {
            failures.append("closing a pane before a pinned pane did not remap its index")
        }
        return failures
    }

    /// A combined tab keeps its own panes: selecting it shows them, any other tab brings back the normal panes, which
    /// change independently, and ungrouping the shown combined tab brings back the normal panes too.
    static func runPaneGroupChecks() -> [String] {
        var failures: [String] = []
        let (session, model) = fixture(registering: [0, 1, 2, 3])
        let ids = session.windows.map(\.id)
        let halves = WorkspaceGridSize(columns: 2, rows: 1)
        let single = WorkspaceGridSize(columns: 1, rows: 1)
        session.setGrid(halves)
        session.moveWindow(ids[0], toCell: 0)
        session.moveWindow(ids[1], toCell: 1)
        guard session.cells == [ids[0], ids[1]], let group = session.combineVisiblePanes() else {
            return ["the combined tab fixture could not combine two shown panes"]
        }
        if session.numberedTabTargets.contains(group) || session.numberedTabTargets.count != 2 {
            failures.append("numbered shortcuts included the currently displayed combined tab")
        }
        let groupFrames = [model.windows[0].frame, model.windows[1].frame]
        if session.tabEntries != [group, ids[2], ids[3]] || session.groupMembers(group) != [ids[0], ids[1]]
            || session.activeGroupID != group || session.cells != [ids[0], ids[1]] || session.canCombineVisiblePanes
        {
            failures.append("combining the shown panes did not make one tab that shows them")
        }
        if session.basePaneState.gridSize != single || session.basePaneState.customLayout != nil
            || session.basePaneState.cells != [ids[2]] || !session.basePaneState.pinnedCells.isEmpty
        {
            failures.append("combining did not return the normal panes to one pane showing the next tab")
        }
        session.select(ids[3])
        if session.activeGroupID != nil || session.gridSize != single || session.cells != [ids[3]] {
            failures.append("selecting another tab after combining did not show it in one pane")
        }
        session.setGrid(halves)
        session.select(group)
        session.moveWindow(ids[3], toCell: 1)
        if session.groupMembers(group) != [ids[0], ids[3]] || session.tabEntries != [group, ids[1], ids[2]] {
            failures.append("moving a tab into a combined tab's pane did not swap it into the combined tab")
        }
        session.select(ids[2])
        if Set(session.cells.compactMap { $0 }) != [ids[1], ids[2]] {
            failures.append("the normal panes still showed a window that moved into the combined tab")
        }
        session.select(group)
        session.moveWindow(ids[1], toCell: 1)
        session.select(ids[2])
        if session.activeGroupID != nil || session.gridSize != halves || session.selectedID != ids[2]
            || Set(session.cells.compactMap { $0 }) != [ids[2], ids[3]]
        {
            failures.append("selecting another tab did not return to the normal panes")
        }
        session.setGrid(single)
        session.select(group)
        if session.activeGroupID != group || session.gridSize != halves || session.cells != [ids[0], ids[1]]
            || [model.windows[0].frame, model.windows[1].frame] != groupFrames
        {
            failures.append("selecting the combined tab did not bring back its panes and window frames")
        }
        session.select(ids[3])
        if session.activeGroupID != nil || session.gridSize != single || session.cells != [ids[3]] {
            failures.append("changing the normal panes changed the combined tab, or returning to them lost the change")
        }
        session.cycle(1)
        let cycledToGroup = session.activeGroupID == group && session.cells == [ids[0], ids[1]]
        session.cycle(1)
        if !cycledToGroup || session.activeGroupID != nil || session.cells != [ids[2]] {
            failures.append("Control+Tab did not step through the combined tab like any other tab")
        }

        session.select(group)
        session.ungroup(group)
        if session.activeGroupID != nil || session.isPaneGroup(group) || session.tabEntries != ids
            || session.gridSize != single || session.cells != [ids[2]]
        {
            failures.append(
                "ungrouping the shown combined tab did not bring back the normal panes: \(session.gridSize), "
                    + "\(session.cells.map { $0.flatMap(ids.firstIndex) })"
            )
        }
        session.select(ids[0])
        if session.activeGroupID != nil || session.gridSize != single || session.cells != [ids[0]] {
            failures.append("an ungrouped tab did not open in the normal panes")
        }

        let (whole, _) = fixture(registering: [0, 1])
        let wholeIDs = whole.windows.map(\.id)
        whole.setGrid(halves)
        whole.moveWindow(wholeIDs[0], toCell: 0)
        whole.moveWindow(wholeIDs[1], toCell: 1)
        if let wholeGroup = whole.combineVisiblePanes() {
            whole.ungroup(wholeGroup)
            if whole.activeGroupID != nil || whole.gridSize != single || whole.cells != [wholeIDs[0]] {
                failures.append("ungrouping every tab left the normal panes empty")
            }
        } else {
            failures.append("the combined tab fixture could not combine every tab")
        }

        session.setGrid(halves)
        session.moveWindow(ids[0], toCell: 0)
        session.moveWindow(ids[1], toCell: 1)
        guard let regrouped = session.combineVisiblePanes() else {
            return failures + ["the combined tab fixture could not combine the panes again"]
        }
        session.select(ids[3])
        if !session.remove(ids[1], closeWindow: false) || session.groupMembers(regrouped) != [ids[0]]
            || session.tabEntries != [regrouped, ids[2], ids[3]] || model.windows[1].frame != model.windows[1]
            .originalFrame
        {
            failures.append("releasing a combined tab's hidden window did not leave the rest of the combined tab")
        }
        if !session.remove(regrouped, closeWindow: false) || session.isPaneGroup(regrouped)
            || session.windows.map(\.id) != [ids[2], ids[3]] || model.windows[0].frame != model.windows[0].originalFrame
        {
            failures.append("releasing a combined tab did not release all of its windows")
        }

        let (restored, _) = fixture(registering: [0, 1, 2, 3])
        let restoredIDs = restored.windows.map(\.id)
        restored.restorePaneGroups([
            PaneState(
                gridSize: halves, customLayout: nil, cells: [restoredIDs[1], restoredIDs[0]], activeCell: 1,
                pinnedCells: [], lastUnpinnedCell: 1, assignments: [:]
            ),
            // Windows already in a combined tab cannot join another one.
            PaneState(
                gridSize: halves, customLayout: nil, cells: [restoredIDs[0], nil], activeCell: 0,
                pinnedCells: [], lastUnpinnedCell: 0, assignments: [:]
            ),
        ])
        guard let restoredGroup = restored.tabEntries.first(where: restored.isPaneGroup) else {
            return failures + ["restoring a combined tab did not create it"]
        }
        if restored.activeGroupID != nil || restored.tabEntries.count != 3
            || restored.groupMembers(restoredGroup) != [restoredIDs[1], restoredIDs[0]]
            || restored.cells.contains(restoredIDs[0]) || restored.cells.contains(restoredIDs[1])
        {
            failures.append("restoring a combined tab showed its windows in the normal panes or duplicated a window")
        }
        restored.select(restoredGroup)
        if restored.cells != [restoredIDs[1], restoredIDs[0]] || restored.selectedID != restoredIDs[0] {
            failures.append("a restored combined tab did not show its saved panes")
        }
        return failures
    }

    /// Switching between a combined tab and other tabs leaves the hidden windows at their own panes' frames instead of
    /// resizing them to the panes now shown; they still follow the workspace when it moves or resizes.
    static func runPaneGroupParkingChecks() -> [String] {
        var failures: [String] = []
        let (session, model) = fixture(registering: [0, 1, 2, 3])
        session.targetFrames = { [weak session] in
            guard let frames = session?.paneLayout.geometry(in: model.target)?.panes else { return [:] }
            return Dictionary(uniqueKeysWithValues: frames.enumerated().map { ($0.offset, $0.element) })
        }
        let ids = session.windows.map(\.id)
        session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        session.moveWindow(ids[0], toCell: 0)
        session.moveWindow(ids[1], toCell: 1)
        guard let group = session.combineVisiblePanes() else {
            return ["the parking fixture could not combine two shown panes"]
        }
        func resized(_ indexes: [Int]) -> [Int] {
            model.operations.compactMap { operation in
                if case let .resize(index) = operation, indexes.contains(index) { return index }
                return nil
            }
        }
        let groupFrames = [model.windows[0].frame, model.windows[1].frame]
        model.operations.removeAll()
        session.select(ids[3])
        let normalFrames = [model.windows[2].frame, model.windows[3].frame]
        if !resized([0, 1]).isEmpty || [model.windows[0].frame, model.windows[1].frame] != groupFrames {
            failures.append("showing a normal tab resized the hidden combined tab's windows: \(resized([0, 1]))")
        }
        model.operations.removeAll()
        session.select(group)
        if !resized([0, 1, 2, 3]).isEmpty || [model.windows[2].frame, model.windows[3].frame] != normalFrames
            || [model.windows[0].frame, model.windows[1].frame] != groupFrames
        {
            failures.append("returning to the combined tab resized windows: \(resized([0, 1, 2, 3]))")
        }
        model.operations.removeAll()
        session.select(ids[2])
        if !resized([0, 1, 2, 3]).isEmpty {
            failures.append("returning to a normal tab resized windows: \(resized([0, 1, 2, 3]))")
        }

        // Hidden windows follow the workspace: a move keeps their size, a resize keeps them inside it.
        session.select(group)
        model.operations.removeAll()
        model.target = model.target.offsetBy(dx: 30, dy: 20)
        session.sync()
        let moved = [model.windows[2].frame, model.windows[3].frame]
        if moved != normalFrames.map({ $0.offsetBy(dx: 30, dy: 20) }) || !resized([2, 3]).isEmpty {
            failures.append("hidden normal tabs did not move with the workspace without resizing: \(moved)")
        }
        model.target.size.width -= 200
        session.sync()
        if !model.target.contains(model.windows[2].frame) || !model.target.contains(model.windows[3].frame) {
            failures.append("hidden normal tabs did not stay inside the resized workspace")
        }
        session.select(ids[2])
        if model.windows[2].frame != model.target {
            failures.append("a normal tab shown after a workspace resize did not fill its pane")
        }

        // A combined tab keeps the dividers the user moved, so showing it again doesn't resize its windows.
        let (weighted, weightedModel) = fixture(registering: [0, 1, 2])
        weighted.targetFrames = { [weak weighted] in
            guard let frames = weighted?.paneLayout.geometry(in: weightedModel.target)?.panes else { return [:] }
            return Dictionary(uniqueKeysWithValues: frames.enumerated().map { ($0.offset, $0.element) })
        }
        let weightedIDs = weighted.windows.map(\.id)
        let halves = WorkspaceGridSize(columns: 2, rows: 1)
        weighted.setGrid(halves)
        weighted.moveWindow(weightedIDs[0], toCell: 0)
        weighted.moveWindow(weightedIDs[1], toCell: 1)
        let shares = GridWeights(columns: [0.7, 0.3], rows: [1])
        weighted.updateGridWeights(shares)
        weighted.sync()
        guard let weightedGroup = weighted.combineVisiblePanes() else {
            return failures + ["the divider fixture could not combine two shown panes"]
        }
        let weightedFrames = [weightedModel.windows[0].frame, weightedModel.windows[1].frame]
        weighted.select(weightedIDs[2])
        if weighted.gridWeights != nil {
            failures.append("the normal panes took the combined tab's divider positions")
        }
        weightedModel.operations.removeAll()
        weighted.select(weightedGroup)
        let resizedMembers = weightedModel.operations.filter { $0 == .resize(0) || $0 == .resize(1) }
        if weighted.gridWeights != shares || !resizedMembers.isEmpty
            || [weightedModel.windows[0].frame, weightedModel.windows[1].frame] != weightedFrames
        {
            failures.append("showing the combined tab again lost its divider positions or resized its windows")
        }

        // The grid view shows the shares it is given and reports the ones the user sets.
        let grid = WorkspaceGridView(frame: NSRect(x: 0, y: 0, width: 1006, height: 600))
        var reported: GridWeights?
        grid.onGridWeightsChange = { reported = $0 }
        grid.setGrid(halves, activeCell: 0, weights: shares)
        grid.layoutSubtreeIfNeeded()
        let widths = grid.areas.map(\.frame.width)
        if widths.count != 2 || abs(widths[0] / (widths[0] + widths[1]) - 0.7) > 0.01 {
            failures.append("the grid view did not show the given divider position: \(widths)")
        }
        grid.setGrid(halves, activeCell: 0)
        let equalWidths = grid.areas.map(\.frame.width)
        if equalWidths.count != 2 || abs(equalWidths[0] - equalWidths[1]) > 1 {
            failures.append("the grid view kept a divider position for a grid with equal shares: \(equalWidths)")
        }
        grid.setGrid(halves, activeCell: 0, weights: shares)
        grid.equalizeGrid()
        if reported != GridWeights(columns: [0.5, 0.5], rows: [1]) {
            failures.append("equalizing the grid did not report its shares: \(String(describing: reported))")
        }
        return failures
    }

    /// A combined tab left with one pane stops being one: its window stays shown as a normal tab, and its other windows
    /// become normal tabs too, without switching to the normal panes.
    static func runSinglePaneGroupDissolveChecks() -> [String] {
        var failures: [String] = []
        let halves = WorkspaceGridSize(columns: 2, rows: 1)
        func combined() -> (WindowSession, Model, [UUID], UUID)? {
            let (session, model) = fixture(registering: [0, 1, 2, 3])
            let ids = session.windows.map(\.id)
            session.setGrid(halves)
            session.moveWindow(ids[0], toCell: 0)
            session.moveWindow(ids[1], toCell: 1)
            guard let group = session.combineVisiblePanes() else { return nil }
            session.select(ids[0])
            return (session, model, ids, group)
        }
        func check(_ label: String, _ session: WindowSession, _ ids: [UUID], _ group: UUID, presented: Int) {
            if session.activeGroupID != nil || session.isPaneGroup(group) || session.cells != [ids[0]]
                || session.selectedID != ids[0] || session.tabEntries != ids
            {
                failures.append(
                    "\(label) did not turn the one-pane combined tab into normal tabs in place: "
                        + "\(session.cells.map { $0.flatMap(ids.firstIndex) }), selected "
                        + "\(session.selectedID.flatMap(ids.firstIndex).map(String.init) ?? "none"), "
                        + "\(session.tabEntries.count) tabs"
                )
            }
            if presented != 0 {
                failures.append("\(label) switched the shown tab while ending the combined tab")
            }
        }
        guard let (closing, closingModel, closingIDs, closingGroup) = combined() else {
            return ["the one-pane fixture could not combine two shown panes"]
        }
        var switched = 0
        closing.onPresentedFrame = { frame in
            closingModel.presentedFrames.append(frame)
            if let frame, frame != closingModel.windows[0].frame { switched += 1 }
        }
        closing.closePane(at: 1)
        check("closing a combined tab's other pane", closing, closingIDs, closingGroup, presented: switched)

        guard let (gridded, griddedModel, griddedIDs, griddedGroup) = combined() else {
            return failures + ["the one-pane fixture could not combine two shown panes"]
        }
        switched = 0
        gridded.onPresentedFrame = { frame in
            if let frame, frame != griddedModel.windows[0].frame { switched += 1 }
        }
        gridded.setGrid(.single)
        check("choosing 1×1 for a combined tab", gridded, griddedIDs, griddedGroup, presented: switched)

        let (restored, _) = fixture(registering: [0, 1, 2])
        let restoredIDs = restored.windows.map(\.id)
        restored.restorePaneGroups([
            PaneState(
                gridSize: .single, customLayout: nil, cells: [restoredIDs[1]], activeCell: 0,
                pinnedCells: [], lastUnpinnedCell: 0, assignments: [:]
            ),
        ])
        if restored.tabEntries.contains(where: restored.isPaneGroup) {
            failures.append("a saved combined tab with one pane was restored as a combined tab")
        }
        return failures
    }

    /// The combine button, the combined tab's title and context menu, and saving and restoring combined tabs.
    static func runPaneGroupUIChecks() -> [String] {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            return ["combined tab fixture needs the Dock for an application with a bundle identifier"]
        }
        var failures: [String] = []
        let model = Model(windowCount: 4)
        let restoredModel = Model(windowCount: 4)
        let controller = WorkspaceController(name: "Combined tabs", access: access(for: model))
        let restored = WorkspaceController(name: "Restored combined tabs", access: access(for: restoredModel))
        defer {
            for controller in [controller, restored] {
                controller.quitting = true
                controller.window.orderOut(nil)
            }
        }
        guard let chrome = controller.window.contentView as? WorkspaceChromeView else {
            return ["combined tab fixture could not find its chrome"]
        }
        let window = controller.window
        window.setFrame(NSRect(x: 120, y: 140, width: 900, height: 600), display: false)
        func candidates(_ model: Model) -> [WindowCandidate] {
            model.windows.indices.map {
                WindowCandidate(element: model.windows[$0].element, application: dock, title: "Pane \($0)")
            }
        }
        func tabButtons() -> [NSButton] {
            chrome.layoutSubtreeIfNeeded()
            return chrome.tabs.arrangedSubviews.compactMap {
                ($0 as? WorkspaceTabGroup)?.arrangedSubviews.first as? NSButton
            }.sorted { $0.tag < $1.tag }
        }
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1
            )!
        }
        func combineItem() -> NSMenuItem? {
            let menu = controller.activePaneMenu()
            menu.update()
            return menu.item(withTitle: L("表示中のペインを1つのタブにまとめる"))
        }
        controller.session.add(candidates(model))
        chrome.layoutSubtreeIfNeeded()
        if tabButtons().contains(where: { ($0.cell as? WorkspaceTabButtonCell)?.commonTitlePrefix != "Pane " }) {
            failures.append("the controller did not identify same-app window titles for prefix shortening")
        }
        controller.setShortensCommonTabPrefixes(false)
        if tabButtons().contains(where: { ($0.cell as? WorkspaceTabButtonCell)?.commonTitlePrefix != "" }) {
            failures.append("the controller did not apply the prefix-shortening option")
        }
        controller.setShortensCommonTabPrefixes(true)
        if chrome.combineButton.isEnabled || combineItem()?.isEnabled != false {
            failures.append("combining was available with a single pane")
        }
        let halves = WorkspaceGridSize(columns: 2, rows: 1)
        let single = WorkspaceGridSize(columns: 1, rows: 1)
        let ids = controller.session.windows.map(\.id)
        controller.session.setGrid(halves)
        controller.session.moveWindow(ids[0], toCell: 0)
        controller.session.moveWindow(ids[1], toCell: 1)
        guard chrome.combineButton.isEnabled, combineItem()?.isEnabled == true,
              let action = chrome.combineButton.action,
              NSApp.sendAction(action, to: chrome.combineButton.target, from: chrome.combineButton),
              let group = controller.session.activeGroupID
        else { return failures + ["the combine button could not combine two shown panes"] }
        if tabButtons().map(\.title) != ["Pane 0|Pane 1", "Pane 2", "Pane 3"] {
            failures.append("the combined tab was not one tab titled after its windows: \(tabButtons().map(\.title))")
        }
        if tabButtons().first?.image != nil
            || (tabButtons().first?.cell as? WorkspaceTabButtonCell)?.combinedWindows
            .map({ $0.icon != nil }) != [true, true]
        {
            failures.append("the combined tab had its own icon instead of one icon per window")
        }
        chrome.showsTabIconsOnly = true
        if let iconTab = tabButtons().first,
           iconTab.image?.isTemplate != false || !iconTab.title.isEmpty || iconTab
               .accessibilityLabel() != "Pane 0|Pane 1"
               || (iconTab.cell as? WorkspaceTabButtonCell)?.combinedWindows.isEmpty != true
        {
            failures.append("an icon-only combined tab did not show its windows' icons under its windows' names")
        }
        chrome.showsTabIconsOnly = false
        if !chrome.combineButton.isEnabled || !chrome.combineButtonUngroups
            || chrome.combineButton.accessibilityLabel() != L("タブのまとめを解除") || combineItem()?.isEnabled != false
        {
            failures.append("the combine button did not turn into ungrouping while a combined tab was shown")
        }

        // Save while the combined tab is shown, with different normal panes.
        controller.session.setCustomTabName("Layout", for: group)
        controller.session.select(ids[2])
        controller.session.setGrid(single)
        controller.session.select(group)
        if tabButtons().first?.title != "Layout" {
            failures.append("switching away and back lost the combined tab name")
        }
        do {
            let saved = try JSONDecoder().decode(
                SavedWorkspace.self, from: JSONEncoder().encode(controller.savedWorkspace())
            )
            if saved.windows.map(\.title) != ["Pane 0", "Pane 1", "Pane 2", "Pane 3"]
                || saved.columns != 1 || saved.rows != 1
                || saved.paneGroups != [
                    SavedPaneGroup(columns: 2, rows: 1, cells: [0, 1], activeCell: 1, pinnedPanes: [],
                                   customTabName: "Layout"),
                ]
            {
                failures.append("saving did not keep the normal panes and the combined tab apart: \(saved)")
            }
            let available = candidates(restoredModel)
            restored.restoreLayout(saved)
            let matches = SavedLayout.matches(saved.windows, among: available) { element in
                restoredModel.windows[try restoredModel.index(of: element)].frame
            }
            restored.session.add(available)
            restored.restorePaneGroups(saved, windows: available, matches: matches)
            let restoredIDs = restored.session.windows.map(\.id)
            let restoredGroup = restored.session.tabEntries.first(where: restored.session.isPaneGroup)
            if restored.session.tabEntries.count != 3 || restored.session.gridSize != single
                || restoredGroup.map(restored.session.groupMembers) != [restoredIDs[0], restoredIDs[1]]
                || restoredGroup.flatMap({ restored.session.customTabName(for: $0) }) != "Layout"
            {
                failures.append("restoring did not recreate the combined tab next to the normal panes")
            }
        } catch {
            failures.append("combined tab persistence failed: \(error)")
        }
        controller.session.setCustomTabName(nil, for: group)

        chrome.onReorderTabs?([1, 0, 2])
        if controller.session.tabEntries != [ids[2], group, ids[3]]
            || controller.session.windows.map(\.id) != [ids[2], ids[0], ids[1], ids[3]]
        {
            failures.append("reordering the tab bar split up the combined tab's windows")
        }

        guard let groupTab = tabButtons().first(where: { $0.title.contains(CombinedTabTitle.separator) }) else {
            return failures + ["the combined tab disappeared"]
        }
        let menu = groupTab.menu(for: event(.rightMouseDown))
        menu?.update()
        guard let ungroup = menu?.item(withTitle: L("タブのまとめを解除")), ungroup.isEnabled,
              menu?.item(withTitle: L("ペイン")) == nil
        else { return failures + ["the combined tab's context menu had no ungroup item, or had pane items"] }
        guard let ungroupAction = ungroup.action, NSApp.sendAction(ungroupAction, to: ungroup.target, from: ungroup)
        else { return failures + ["the combined tab's ungroup item could not be chosen"] }
        if controller.session.isPaneGroup(group) || controller.session.cells != [ids[2]]
            || controller.session.gridSize != single || tabButtons().count != 4
        {
            failures.append("ungrouping from the context menu did not return to separate tabs in the normal panes")
        }
        controller.session.setGrid(halves)
        controller.session.moveWindow(ids[0], toCell: 0)
        controller.session.moveWindow(ids[1], toCell: 1)

        // A narrow combined tab shortens each window's name rather than cutting off the later ones.
        let longName = "window-driven-workspace.md — window_switcher — a document with a long name"
        model.titles = [0: longName, 1: "ssh ks000", 2: "Pane 2", 3: "Pane 3"]
        controller.session.pruneClosedWindows()
        guard let combineAction = chrome.combineButton.action,
              NSApp.sendAction(combineAction, to: chrome.combineButton.target, from: chrome.combineButton),
              let longGroup = controller.session.activeGroupID,
              let longTab = tabButtons().first(where: { $0.title.contains(CombinedTabTitle.separator) }),
              let longCell = longTab.cell as? WorkspaceTabButtonCell,
              let bitmap = longTab.bitmapImageRepForCachingDisplay(in: longTab.bounds)
        else { return failures + ["the combine button could not combine windows with long names"] }
        // Distinct icons mark the two name slots in the rendered tab.
        longCell.combinedWindows = longCell.combinedWindows.enumerated().map { index, member in
            (member.name, member.icon.map { _ in
                NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
                    (index == 0 ? NSColor.red : .blue).setFill()
                    rect.fill()
                    return true
                }
            })
        }
        longTab.cacheDisplay(in: longTab.bounds, to: bitmap)
        func iconColumns(red: Bool) -> [Int] {
            (0 ..< bitmap.pixelsWide).filter { x in
                guard let c = bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB) else {
                    return false
                }
                let channel = red ? c.redComponent : c.blueComponent
                return c.alphaComponent > 0.9 && channel - c.greenComponent > 0.5
                    && channel - (red ? c.blueComponent : c.redComponent) > 0.5
            }
        }
        if let first = iconColumns(red: true).last, let second = iconColumns(red: false).first {
            if second <= first + 10 || second >= bitmap.pixelsWide - 20 || longTab.title != longName + "|ssh ks000" {
                failures.append("a narrow combined tab did not leave room for both names")
            }
        } else {
            failures.append("a narrow combined tab did not draw both icons at full opacity")
        }
        let base = controller.session.basePaneState
        NSApp.sendAction(combineAction, to: chrome.combineButton.target, from: chrome.combineButton)
        if controller.session.isPaneGroup(longGroup) || controller.session.gridSize != base.gridSize
            || controller.session.customLayout != base.customLayout || controller.session.cells != base.cells
            || chrome.combineButtonUngroups || chrome.combineButton.isEnabled
            || chrome.combineButton.accessibilityLabel() != L("表示中のペインを1つのタブにまとめる")
        {
            failures.append("the combine button did not ungroup the shown combined tab into the normal panes")
        }
        return failures
    }

    /// With app grouping, a combined tab's windows stay in their app's chooser, dimmed and unavailable, and the app's
    /// icon opens another of its windows even when a combined one was used last.
    static func runCombinedTabAppChooserChecks() -> [String] {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            return ["combined app chooser fixture needs the Dock for an application with a bundle identifier"]
        }
        let model = Model(windowCount: 4)
        let controller = WorkspaceController(name: "Combined app chooser", access: access(for: model))
        guard let chrome = controller.window.contentView as? WorkspaceChromeView else {
            return ["combined app chooser fixture could not find its chrome"]
        }
        defer {
            chrome.dismissAppTabChooser()
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        let window = controller.window
        window.setFrame(NSRect(x: 120, y: 140, width: 900, height: 600), display: false)
        window.orderFrontRegardless()
        var pointer = NSPoint.zero
        chrome.tabPointerLocation = { pointer }
        func pump(_ seconds: TimeInterval) {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        }
        controller.session.add(model.windows.indices.map {
            WindowCandidate(element: model.windows[$0].element, application: dock, title: "Pane \($0)")
        })
        let ids = controller.session.windows.map(\.id)
        controller.session.select(ids[3])
        controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        controller.session.moveWindow(ids[1], toCell: 1)
        controller.session.moveWindow(ids[0], toCell: 0)
        controller.session.select(ids[0])
        guard let combined = controller.session.combineVisiblePanes(),
              controller.session.groupMembers(combined) == [ids[0], ids[1]],
              let combinedUse = controller.session.lastUse(ofTabEntry: ids[0]),
              let looseUse = controller.session.lastUse(ofTabEntry: ids[3]), combinedUse > looseUse
        else { return ["the fixture could not combine the most recently used window"] }
        controller.setGroupsTabsByApp(true)
        chrome.layoutSubtreeIfNeeded()
        let tabs = zip(controller.session.tabEntries, chrome.tabs.arrangedSubviews.compactMap {
            $0 as? WorkspaceTabGroup
        })
        guard let iconTab = tabs.first(where: { !$0.1.isHidden && !controller.session.isPaneGroup($0.0) }),
              let iconButton = iconTab.1.arrangedSubviews.first as? NSButton
        else { return ["the app's windows had no icon tab beside the combined tab"] }
        let (iconID, icon) = iconTab
        var failures: [String] = []
        if iconID != ids[3] {
            failures.append("the app's icon did not stand for its most recently used window outside the combined tab")
        }
        icon.mouseEntered(with: NSEvent.mouseEvent(
            with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 0, pressure: 0
        )!)
        func buttons(in view: NSView) -> [WorkspaceTabButton] {
            let children = view.subviews.flatMap(buttons(in:))
            return (view as? WorkspaceTabButton).map { [$0] + children } ?? children
        }
        let choices = Dictionary(
            NSApp.windows.filter { $0 !== window && $0.isVisible }.compactMap(\.contentView).flatMap(buttons(in:))
                .compactMap { button in (button.cell?.representedObject as? UUID).map { ($0, button) } },
            uniquingKeysWith: { first, _ in first }
        )
        guard chrome.isAppTabChooserShown, Set(choices.keys) == Set(ids) else {
            return failures + ["the app's chooser did not list its combined windows as well: "
                + "\(choices.keys.compactMap(ids.firstIndex(of:)).sorted())"]
        }
        for id in ids {
            guard let choice = choices[id], let view = choice.superview as? WorkspaceTabGroup else { continue }
            let combinedWindow = id == ids[0] || id == ids[1]
            let marked = view.subviews.contains { $0 is ApplicationTabChooser.IconTargetMarker }
            if choice.isEnabled == combinedWindow || (view.alphaValue < 1) != combinedWindow
                || choice.toolTip?.contains(L("まとめたタブにあります")) != combinedWindow || marked != (id == ids[3])
            {
                failures.append("Pane \(ids.firstIndex(of: id) ?? -1) was not shown as "
                    + (combinedWindow ? "an unavailable window of the combined tab" : "an available window")
                    + ": enabled \(choice.isEnabled), alpha \(view.alphaValue), marked \(marked), "
                    + "help \(choice.toolTip ?? "")")
            }
        }
        guard let combinedChoice = choices[ids[0]], let combinedView = combinedChoice.superview as? WorkspaceTabGroup,
              let looseView = choices[ids[2]]?.superview as? WorkspaceTabGroup,
              let combinedWindow = combinedView.window, let looseWindow = looseView.window
        else { return failures + ["the chooser's windows had no tab views"] }
        func center(_ view: NSView, in window: NSWindow) -> NSPoint {
            let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
            return NSPoint(x: frame.midX, y: frame.midY)
        }
        pointer = center(combinedView, in: combinedWindow)
        combinedView.mouseEntered(with: NSEvent.mouseEvent(
            with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: combinedWindow.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0
        )!)
        pump(0.3)
        if combinedView.isHovered || chrome.isPointerOverTab(ids[0], at: pointer) {
            failures.append("hovering a combined window in the chooser highlighted it")
        }
        let rightClick = NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: combinedWindow.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        )!
        if combinedChoice.menu(for: rightClick) != nil || combinedView.onSpringLoad != nil {
            failures.append("a combined window in the chooser could still be opened from its menu or by a drag")
        }
        pointer = center(looseView, in: looseWindow)
        pump(0.3)
        if !looseView.isHovered {
            failures.append("hovering an available window in the chooser did not highlight it")
        }
        chrome.dismissAppTabChooser()
        if let action = iconButton.action {
            NSApp.sendAction(action, to: iconButton.target, from: iconButton)
        }
        if controller.session.selectedID != ids[3] || controller.session.activeGroupID != nil {
            failures.append("clicking the app's icon did not open its window outside the combined tab")
        }
        return failures
    }

    static func runTabSelectionFeedbackChecks() -> [String] {
        var failures: [String] = []
        for autoHide in [false, true] {
            let model = Model(windowCount: 3)
            var client = access(for: model)
            var observe: ((String) -> Void)?
            let focus = client.focus
            client.focus = { element, application in
                observe?("focus")
                try focus(element, application)
            }
            let minimize = client.minimize
            client.minimize = { element, minimized in
                observe?("presentation")
                return try minimize(element, minimized)
            }
            let controller = WorkspaceController(name: "Selection feedback", access: client)
            defer {
                observe = nil
                controller.quitting = true
                controller.setAutoHideTabs(false)
                controller.window.orderOut(nil)
            }
            guard let chrome = controller.window.contentView as? WorkspaceChromeView else {
                return failures + ["selection feedback fixture could not find its chrome"]
            }
            controller.session.add(model.windows.map {
                WindowCandidate(element: $0.element, application: .current, title: "Selection probe")
            })
            controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
            controller.session.setPanePinned(true, at: 0)
            controller.setAutoHideTabs(autoHide)
            chrome.setAutoHiddenToolbarVisible(true)
            controller.window.orderFrontRegardless()
            chrome.layoutSubtreeIfNeeded()
            guard let original = controller.session.cells[1],
                  let hidden = controller.session.windows
                      .first(where: { controller.session.cellIndex(for: $0.id) == nil })
            else { return failures + ["selection feedback fixture had no hidden tab"] }
            let ids = controller.session.windows.map(\.id)
            func tab(for id: UUID) -> WorkspaceTabGroup? {
                chrome.tabs.arrangedSubviews.compactMap { $0 as? WorkspaceTabGroup }.first {
                    ($0.arrangedSubviews.first as? NSButton)?.tag == ids.firstIndex(of: id)
                }
            }
            var expected = hidden.id
            var operation = "click"
            var observed: Set<String> = []
            observe = { phase in
                guard observed.insert(phase).inserted else { return }
                let highlighted = chrome.tabs.arrangedSubviews.filter { $0.layer?.borderWidth == 2 }
                if highlighted.count != 1 || highlighted.first !== tab(for: expected) {
                    failures.append("\(operation), auto-hide \(autoHide): tab highlight was late at AX \(phase)")
                }
                if chrome.tabs.window?.viewsNeedDisplay != false {
                    failures.append("\(operation), auto-hide \(autoHide): tab drawing was pending at AX \(phase)")
                }
            }
            guard let button = tab(for: hidden.id)?.arrangedSubviews.first as? NSButton,
                  let action = button.action, NSApp.sendAction(action, to: button.target, from: button)
            else { return failures + ["selection feedback fixture could not click the hidden tab"] }
            if observed != ["focus", "presentation"] {
                failures.append("tab click did not exercise focus and presentation")
            }
            expected = original
            operation = "cycle"
            observed = []
            controller.session.cycle(1)
            if observed != ["focus", "presentation"] {
                failures.append("tab cycle did not exercise focus and presentation")
            }
        }
        return failures
    }

    /// Speakers follow the windows playing audio, through tab re-renders and during a tab drag. A browser window plays
    /// only while one of its tabs may play; other windows play with their application.
    static func runAudioIndicatorChecks() -> [String] {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            return ["audio indicator fixture needs the Dock as a second application"]
        }
        final class Observation {
            let onChange: @MainActor @Sendable () -> Void
            init(_ onChange: @escaping @MainActor @Sendable () -> Void) { self.onChange = onChange }
        }
        var failures: [String] = []
        let model = Model(windowCount: 3)
        var playing: Set<pid_t> = []
        var browserTabs: [Int: BrowserWindowTabs] = [:]
        var reads = 0
        var mouseDown = false
        var dragOnNextRead = false
        var observations: [pid_t: Observation] = [:]
        weak var observedSelf: Observation?
        let tabSource = BrowserTabSource(
            read: { windows, completion in
                reads += 1
                if dragOnNextRead {
                    dragOnNextRead = false
                    mouseDown = true
                    return completion(nil)
                }
                completion(windows.map { window in
                    (try? model.index(of: window)).flatMap { browserTabs[$0] } ?? .noTabStrip
                })
            },
            observe: { pid, onChange, completion in
                let observation = Observation(onChange)
                observations[pid] = observation
                completion(observation)
            },
            forget: { _ in }
        )
        let audio = AudioPlaybackMonitor(
            hold: 0, playingApplications: { playing }, browserTabs: tabSource, mouseDown: { mouseDown }
        )
        let controller = WorkspaceController(name: "Audio indicator", access: access(for: model), audio: audio)
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        guard let chrome = controller.window.contentView as? WorkspaceChromeView else {
            return ["audio indicator fixture could not find its chrome"]
        }
        controller.session.add([
            WindowCandidate(element: model.windows[0].element, application: .current, title: "Playing tab probe"),
            WindowCandidate(element: model.windows[1].element, application: .current, title: "Silent tab probe"),
            WindowCandidate(element: model.windows[2].element, application: dock, title: "Other app probe"),
        ])
        chrome.layoutSubtreeIfNeeded()
        let buttons = chrome.tabs.arrangedSubviews.compactMap {
            ($0 as? WorkspaceTabGroup)?.arrangedSubviews.first as? WorkspaceTabButton
        }
        guard buttons.count == 3 else { return ["audio indicator fixture expected 3 tabs, found \(buttons.count)"] }
        let described = L("音声を再生中")
        func states() -> [Bool] {
            buttons.map { $0.audioIndicator?.isHidden == false && $0.accessibilityHelp()?.contains(described) == true }
        }
        func expect(_ expected: [Bool], _ step: String, wait: Bool = true) {
            let deadline = Date().addingTimeInterval(wait ? 2 : 0)
            while states() != expected, Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            let speakers = buttons.map { $0.audioIndicator?.isHidden == false }
            let toolTips = buttons.map { $0.accessibilityHelp()?.contains(described) == true }
            if speakers != expected || toolTips != expected {
                failures.append("\(step): speakers \(speakers), tooltips \(toolTips), expected \(expected)")
            }
        }
        expect([false, false, false], "before playback")
        browserTabs = [0: .tabs([.silent, .playing]), 1: .tabs([.silent])]
        playing = [getpid()]
        audio.refresh()
        expect([false, false, false], "before the tabs were read", wait: false)
        if observations[getpid()] != nil {
            failures.append("rendering a tab synchronously registered a browser observer")
        }
        expect([true, false, false], "while one browser window plays")
        controller.setShowsAudioIndicators(false)
        expect([false, false, false], "after turning tab speakers off", wait: false)
        audio.refresh()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        expect([false, false, false], "after a playback refresh with tab speakers off", wait: false)
        controller.setShowsAudioIndicators(true)
        expect([true, false, false], "after turning tab speakers back on")
        let beforeRefresh = reads
        audio.refresh()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        if reads != beforeRefresh {
            failures.append("unchanged Core Audio output rescanned an observed browser")
        }
        browserTabs = [0: .tabs([.muted]), 1: .tabs([.otherAlert])]
        observedSelf = observations[getpid()]
        observations[getpid()]?.onChange()
        let beforeDrag = reads
        CFRunLoopRunInMode(CFRunLoopMode(RunLoop.Mode.eventTracking.rawValue as CFString), 0.4, false)
        if reads != beforeDrag {
            failures.append("a tab rename started a browser scan during mouse tracking")
        }
        // During a native Chrome drag WindowDock's run loop remains in its default mode.
        dragOnNextRead = true
        RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        if !mouseDown { failures.append("the pending browser read did not resume outside mouse tracking") }
        let interrupted = reads
        for _ in 0 ..< 10 { observations[getpid()]?.onChange() }
        RunLoop.current.run(until: Date().addingTimeInterval(0.55))
        if reads != interrupted { failures.append("scanned the browser while its tab was being torn off") }
        expect([true, false, false], "while tearing off the playing tab", wait: false)
        mouseDown = false
        expect([false, true, false], "after the browser tab drag ended")
        if reads != interrupted + 1 { failures.append("the tab tear-off did not settle in one scan") }
        controller.session.select(controller.session.windows[1].id)
        expect([false, true, false], "after selecting another tab")
        guard let dragged = buttons[2].superview as? WorkspaceTabGroup else {
            return failures + ["audio indicator fixture lost its third tab"]
        }
        chrome.beginTabDrag(source: buttons[2], token: "audio-indicator-probe")
        playing = [dock.processIdentifier]
        audio.refresh()
        expect([false, false, true], "during a tab drag, for an app without tabs")
        if !dragged.isFloating || chrome.tabs.arrangedSubviews.contains(dragged) {
            failures.append("a playback change ended the tab drag")
        }
        chrome.endTabDrag()
        observations = [:]
        if observedSelf != nil { failures.append("tabs were still observed after their application went quiet") }
        playing = []
        audio.refresh()
        expect([false, false, false], "after playback")
        return failures
    }

    static func runNestedPaneUIChecks() -> [String] {
        var failures: [String] = []
        let model = Model(windowCount: 3)
        let controller = WorkspaceController(name: "Nested panes", access: access(for: model))
        let restored = WorkspaceController(name: "Restored panes")
        defer {
            for controller in [controller, restored] {
                controller.quitting = true
                controller.setAutoHideTabs(false)
                controller.window.orderOut(nil)
            }
        }
        guard let chrome = controller.window.contentView as? WorkspaceChromeView,
              let restoredChrome = restored.window.contentView as? WorkspaceChromeView
        else {
            return ["nested pane fixture could not find its chrome"]
        }
        let window = controller.window
        window.setFrame(NSRect(x: 120, y: 140, width: 900, height: 600), display: false)
        restored.window.setFrame(window.frame, display: false)
        controller.session.add(
            model.windows.map {
                WindowCandidate(element: $0.element, application: .current, title: "Nested probe")
            }
        )
        let singlePaneMenu = controller.activePaneMenu()
        singlePaneMenu.update()
        if singlePaneMenu.item(withTitle: L("ペインを固定"))?.isEnabled != false {
            failures.append("a single pane's pin action became enabled after menu validation")
        }
        controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        chrome.layoutSubtreeIfNeeded()
        let left = chrome.gridAreas[0].frame
        func event(_ type: NSEvent.EventType, _ location: NSPoint = .zero) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1
            )!
        }
        func perform(_ title: String, in menu: NSMenu?) {
            guard let item = menu?.item(withTitle: L(title)), let action = item.action,
                  NSApp.sendAction(action, to: item.target, from: item)
            else {
                failures.append("nested pane menu could not perform \(title)")
                return
            }
            chrome.layoutSubtreeIfNeeded()
        }
        let rightTab = chrome.tabs.arrangedSubviews.compactMap {
            ($0 as? WorkspaceTabGroup)?.arrangedSubviews.first as? NSButton
        }.first { $0.tag == 0 }
        let menu = rightTab?.menu(for: event(.rightMouseDown))
        perform("上下に分割", in: menu?.item(withTitle: L("ペイン"))?.submenu)
        guard chrome.gridAreas.count == 3 else { return failures + ["tab pane menu did not create a nested split"] }
        let pinMenu = chrome.gridAreas[0].menu(for: event(.rightMouseDown))
        pinMenu?.update()
        if pinMenu?.item(withTitle: L("ペインを固定"))?.isEnabled != true {
            failures.append("splitting a pane did not enable its pin action")
        }
        perform("ペインを固定", in: pinMenu)
        let pinnedID = controller.session.cells[0]
        let pinnedTag = controller.session.windows.firstIndex { $0.id == pinnedID }
        let pinnedTab = chrome.tabs.arrangedSubviews.compactMap { $0 as? WorkspaceTabGroup }.first {
            ($0.arrangedSubviews.first as? NSButton)?.tag == pinnedTag
        }
        if !controller.session.isPanePinned(0)
            || pinnedTab?.subviews.compactMap({ $0 as? NSImageView }).first?.isHidden != false
        {
            failures.append("pinning a pane did not update its pin marker")
        }
        perform("ペインを固定", in: chrome.gridAreas[0].menu(for: event(.rightMouseDown)))
        if controller.session.isPanePinned(0) {
            failures.append("the pane context menu did not unpin a pinned pane")
        }
        if chrome.gridAreas[0].frame != left || chrome.columnSelector.title != L("カスタム")
            || chrome.rowSelector.title != L("カスタム")
        {
            failures.append("a tab's split changed another pane or did not show Custom in the preset controls")
        }
        let upperRight = chrome.gridAreas[1].frame
        let start = chrome.stage.convert(NSPoint(x: upperRight.midX, y: upperRight.minY - 4), to: nil)
        let end = NSPoint(x: start.x, y: start.y - 40)
        NSApp.postEvent(event(.leftMouseDragged, end), atStart: false)
        NSApp.postEvent(event(.leftMouseUp, end), atStart: false)
        chrome.stage.mouseDown(with: event(.leftMouseDown, start))
        if chrome.gridAreas[0].frame != left || abs(chrome.gridAreas[1].frame.height - upperRight.height - 40) > 0.5
            || controller.session.customLayout != chrome.stage.customLayout
        {
            failures.append("dragging a nested divider changed another pane or did not update the saved proportions")
        }
        controller.session.activateCell(2)
        perform("上下に分割", in: controller.activePaneMenu())
        guard chrome.gridAreas.count == 4, controller.session.cells[3] == nil else {
            return failures + ["splitting without a hidden tab did not create an empty pane"]
        }
        perform("ペインを閉じる", in: chrome.gridAreas[3].menu(for: event(.rightMouseDown)))
        if chrome.gridAreas.count != 3 || controller.session.windows.count != 3 {
            failures.append("an empty pane's context menu released windows or closed the wrong pane")
        }
        controller.setAutoHideTabs(true)
        chrome.layoutSubtreeIfNeeded()
        let snapshot = SavedWorkspace(
            name: controller.name, windows: [], columns: 2, rows: 1,
            autoHideTabs: true, paneLayout: controller.session.customLayout,
            pinnedPanes: [1]
        )
        do {
            let decoded = try JSONDecoder().decode(SavedWorkspace.self, from: JSONEncoder().encode(snapshot))
            restored.restoreLayout(decoded)
            restoredChrome.layoutSubtreeIfNeeded()
            if restored.session.customLayout != snapshot.paneLayout || !restored.autoHideTabs
                || restored.session.pinnedCells != [1]
                || restoredChrome.gridAreas.map(\.frame) != chrome.gridAreas.map(\.frame)
            {
                failures.append(
                    "saving and restoring a nested layout lost its shape, ratios, pin, or auto-hide setting"
                )
            }
            func showsGrid(columns: Int, rows: Int) -> Bool {
                restoredChrome.columnSelector.indexOfSelectedItem == columns - 1
                    && restoredChrome.rowSelector.indexOfSelectedItem == rows - 1
            }
            restored.session.closePane(at: 2)
            if !showsGrid(columns: 2, rows: 1) {
                failures.append("closing the extra pane did not show the remaining 2×1 grid")
            }
            restored.session.splitPane(at: 1, axis: .vertical)
            restored.session.splitPane(at: 0, axis: .vertical)
            if !showsGrid(columns: 2, rows: 2) {
                failures.append("splitting both columns did not show the resulting 2×2 grid")
            }
            let stage = restoredChrome.stage
            let original = stage.areas.map(\.frame)
            if !stage.resizePaneBoundary(at: 2, edge: .bottom, by: 30)
                || restoredChrome.rowSelector.title != L("カスタム") || restoredChrome.columnSelector.title != L("カスタム")
            {
                failures.append("offset row dividers did not change the displayed grid to Custom")
            }
            if stage.areas[0].frame != original[0] || abs(stage.areas[2].frame.height - original[2].height - 30) > 1 {
                failures.append("resizing the top-right pane moved the aligned divider in the left column")
            }
            if !stage.resizePaneBoundary(at: 0, edge: .bottom, by: 30) || !showsGrid(columns: 2, rows: 2) {
                failures.append("aligning the row dividers did not show 2×2 again")
            }
            let legacy = try JSONDecoder().decode(
                SavedWorkspace.self, from: Data(#"{"name":"Legacy","windows":[],"columns":2,"rows":2}"#.utf8)
            )
            restored.restoreLayout(legacy)
            if restored.session.customLayout != nil || restoredChrome.gridAreas.count != 4 || restored.autoHideTabs {
                failures.append("a legacy columns/rows save did not restore as a regular grid")
            }
        } catch {
            failures.append("nested layout persistence failed: \(error)")
        }
        controller.setAutoHideTabs(false)
        chrome.columnSelector.selectItem(at: 1)
        if let action = chrome.columnSelector.action {
            _ = NSApp.sendAction(action, to: chrome.columnSelector.target, from: chrome.columnSelector)
        }
        if controller.session.customLayout != nil || chrome.gridAreas.count != 2 {
            failures.append("choosing a preset after a nested split did not restore the regular grid")
        }
        controller.session.setPanePinned(true, at: 0)
        controller.session.setGrid(.single)
        let collapsedMenu = controller.activePaneMenu()
        collapsedMenu.update()
        let collapsedPin = collapsedMenu.item(withTitle: L("ペインを固定"))
        if collapsedPin?.isEnabled != false || collapsedPin?.state != .off {
            failures.append("returning to one pane did not disable and clear its pin action")
        }
        return failures
    }

    static func runNestedPaneLimitChecks() -> [String] {
        var failures: [String] = []
        let model = Model(windowCount: 16)
        let controller = WorkspaceController(name: "Nested limits", access: access(for: model))
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        guard let chrome = controller.window.contentView as? WorkspaceChromeView else {
            return ["nested limits fixture could not find its chrome"]
        }
        controller.session.onMessage = { model.notices.append($0) }
        controller.session.add(
            model.windows.map {
                WindowCandidate(element: $0.element, application: .current, title: "Nested limit probe")
            }
        )
        let ids = controller.session.windows.map(\.id)
        let selected = controller.session.selectedID
        let rightClick = NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: controller.window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1
        )!
        func menu(for pane: Int) -> NSMenu? {
            guard let id = controller.session.cells[pane], let tag = ids.firstIndex(of: id),
                  let tab = chrome.tabs.arrangedSubviews.compactMap({
                      ($0 as? WorkspaceTabGroup)?.arrangedSubviews.first as? NSButton
                  }).first(where: { $0.tag == tag })
            else { return nil }
            let menu = tab.menu(for: rightClick)?.item(withTitle: L("ペイン"))?.submenu
            menu?.update()
            return menu
        }
        func menuAtStagePoint(_ point: NSPoint) -> NSMenu? {
            let location = chrome.stage.convert(point, to: nil)
            guard let event = NSEvent.mouseEvent(
                with: .rightMouseDown, location: location, modifierFlags: [], timestamp: 0,
                windowNumber: controller.window.windowNumber, context: nil,
                eventNumber: 2, clickCount: 1, pressure: 1
            ) else { return nil }
            return chrome.stage.menu(for: event)
        }
        func dividerMenu(at divider: PaneLayout.Divider) -> NSMenu? {
            menuAtStagePoint(NSPoint(x: divider.frame.midX, y: divider.frame.midY))
        }
        func doubleClickStagePoint(_ point: NSPoint) {
            let location = chrome.stage.convert(point, to: nil)
            let down = NSEvent.mouseEvent(
                with: .leftMouseDown, location: location, modifierFlags: [], timestamp: 0,
                windowNumber: controller.window.windowNumber, context: nil,
                eventNumber: 3, clickCount: 2, pressure: 1
            )!
            let up = NSEvent.mouseEvent(
                with: .leftMouseUp, location: location, modifierFlags: [], timestamp: 0,
                windowNumber: controller.window.windowNumber, context: nil,
                eventNumber: 3, clickCount: 2, pressure: 1
            )!
            NSApp.postEvent(up, atStart: false)
            chrome.stage.mouseDown(with: down)
            // An equalizing double-click leaves the release queued; a later drag must not track it.
            _ = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true)
        }
        for title in ["左右に分割", "左右に分割", "上下に分割", "上下に分割"] {
            let count = controller.session.cells.count
            for index in (0 ..< count).reversed() {
                guard let item = menu(for: index)?.item(withTitle: L(title)), item.isEnabled,
                      let action = item.action, NSApp.sendAction(action, to: item.target, from: item)
                else {
                    return failures + ["nested split menu stopped before reaching 4 by 4"]
                }
            }
            if controller.session.cells.count != count * 2 {
                return failures + ["repeated pane splitting stopped at \(controller.session.cells.count) panes"]
            }
            if controller.session.cells.count == 4 {
                let horizontal = menu(for: 0)?.item(withTitle: L("左右に分割"))
                let vertical = menu(for: 0)?.item(withTitle: L("上下に分割"))
                if horizontal?.isEnabled != false || vertical?.isEnabled != true {
                    failures.append("reaching four columns did not disable only horizontal splitting")
                }
            }
        }
        chrome.layoutSubtreeIfNeeded()
        let expectedWidth = (chrome.stage.bounds.width - 3 * chrome.stage.dividerThickness) / 4
        let expectedHeight = (chrome.stage.bounds.height - 3 * chrome.stage.dividerThickness) / 4
        for area in chrome.gridAreas {
            if abs(area.frame.width - expectedWidth) > 0.5 || abs(area.frame.height - expectedHeight) > 0.5 {
                failures.append("repeated menu splits did not reach the regular 4 by 4 pane size")
                break
            }
        }
        if controller.session.windows.map(\.id) != ids || Set(controller.session.cells.compactMap { $0 }) != Set(ids)
            || controller.session.selectedID != selected
        {
            failures.append("deep nesting lost a tab, pane assignment, or the selected window")
        }
        let smallest = menu(for: 15)
        if smallest?.item(withTitle: L("左右に分割"))?.isEnabled != false
            || smallest?.item(withTitle: L("上下に分割"))?.isEnabled != false
            || smallest?.item(withTitle: L("ペインを閉じる"))?.isEnabled != true
        {
            failures.append("the smallest pane did not disable splitting while keeping Close Pane enabled")
        }
        let before = controller.session.customLayout
        controller.session.splitPane(at: 0, axis: .horizontal)
        if controller.session.customLayout != before || model.notices.last?.needsAttention != true {
            failures.append("bypassing the disabled menu exceeded the nesting limit without a notice")
        }

        let nested = PaneLayout.split(axis: .vertical, weights: [4, 1], children: [.pane, .pane])
        let uneven = PaneLayout.split(axis: .horizontal, weights: [3, 1], children: [nested, .pane])
        controller.session.setCustomLayout(uneven)
        model.operations.removeAll()
        let equalizeTitle = L("この分割を均等にする")
        guard let innerEqualize = menu(for: 0)?.item(withTitle: equalizeTitle),
              innerEqualize.isEnabled,
              let action = innerEqualize.action,
              NSApp.sendAction(action, to: innerEqualize.target, from: innerEqualize)
        else {
            return failures + ["an uneven nested split did not offer equalization"]
        }
        let expectedInner = PaneLayout.split(
            axis: .horizontal, weights: [3, 1],
            children: [.split(axis: .vertical, weights: [1, 1], children: [.pane, .pane]), .pane]
        )
        if controller.session.customLayout != expectedInner {
            failures.append("equalizing a pane changed its outer split instead of its nearest nested split")
        }
        if !model.operations.contains(where: {
            if case .resize = $0 { return true }
            return false
        }) {
            failures.append("equalizing a pane did not resize its managed windows")
        }
        if menu(for: 0)?.item(withTitle: equalizeTitle)?.isEnabled != false {
            failures.append("an already-equal nearest split still offered an equalize action")
        }
        guard let outerEqualize = menu(for: 2)?.item(withTitle: equalizeTitle),
              outerEqualize.isEnabled,
              let action = outerEqualize.action,
              NSApp.sendAction(action, to: outerEqualize.target, from: outerEqualize)
        else {
            return failures + ["an uneven outer split did not offer equalization"]
        }
        let expectedOuter = PaneLayout.split(
            axis: .horizontal, weights: [1, 1],
            children: [.split(axis: .vertical, weights: [1, 1], children: [.pane, .pane]), .pane]
        )
        if controller.session.customLayout != expectedOuter {
            failures.append("equalizing the outer split changed the already-balanced nested split")
        }

        controller.session.setCustomLayout(uneven)
        chrome.layoutSubtreeIfNeeded()
        guard let geometry = uneven.geometry(in: chrome.stage.bounds),
              let innerDivider = geometry.dividers.first(where: { $0.path == [0] }),
              let innerDividerMenu = dividerMenu(at: innerDivider),
              let innerDividerItem = innerDividerMenu.item(withTitle: L("上下の分割を均等にする")),
              innerDividerItem.isEnabled,
              let action = innerDividerItem.action,
              NSApp.sendAction(action, to: innerDividerItem.target, from: innerDividerItem)
        else {
            return failures + ["right-clicking a nested divider did not offer its equalize action"]
        }
        if controller.session.customLayout != expectedInner {
            failures.append("right-clicking a nested divider did not equalize its own split")
        }
        controller.session.setCustomLayout(uneven)
        chrome.layoutSubtreeIfNeeded()
        guard let rootDivider = uneven.geometry(in: chrome.stage.bounds)?.dividers.first(where: { $0.path.isEmpty }),
              let rootDividerMenu = dividerMenu(at: rootDivider),
              let rootDividerItem = rootDividerMenu.item(withTitle: L("左右の分割を均等にする")),
              rootDividerItem.isEnabled,
              let action = rootDividerItem.action,
              NSApp.sendAction(action, to: rootDividerItem.target, from: rootDividerItem)
        else {
            return failures + ["right-clicking the root divider did not offer its equalize action"]
        }
        let expectedUnevenRoot = PaneLayout.split(
            axis: .horizontal, weights: [1, 1], children: [nested, .pane]
        )
        if controller.session.customLayout != expectedUnevenRoot {
            failures.append("right-clicking the root divider did not equalize its own split")
        }
        controller.session.setCustomLayout(uneven)
        chrome.layoutSubtreeIfNeeded()
        controller.setEqualizesPanesOnDividerDoubleClick(false)
        if let innerDivider = uneven.geometry(in: chrome.stage.bounds)?.dividers.first(where: { $0.path == [0] }) {
            doubleClickStagePoint(NSPoint(x: innerDivider.frame.midX, y: innerDivider.frame.midY))
            if controller.session.customLayout == expectedInner {
                failures.append("double-clicking a nested divider equalized it with the setting off")
            }
        }
        controller.setEqualizesPanesOnDividerDoubleClick(true)
        controller.session.setCustomLayout(uneven)
        chrome.layoutSubtreeIfNeeded()
        if let innerDivider = uneven.geometry(in: chrome.stage.bounds)?.dividers.first(where: { $0.path == [0] }) {
            doubleClickStagePoint(NSPoint(x: innerDivider.frame.midX, y: innerDivider.frame.midY))
            if controller.session.customLayout != expectedInner {
                failures.append("double-clicking a nested divider did not equalize its own split")
            }
        } else {
            failures.append("could not find a nested divider for the double-click equalization check")
        }
        controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        chrome.layoutSubtreeIfNeeded()
        guard chrome.stage.resizePaneBoundary(at: 0, edge: .right, by: 80) else {
            return failures + ["regular grid fixture could not create an uneven column divider"]
        }
        chrome.layoutSubtreeIfNeeded()
        let gridDividerPoint = NSPoint(
            x: (chrome.gridAreas[0].frame.maxX + chrome.gridAreas[1].frame.minX) / 2,
            y: chrome.stage.bounds.midY
        )
        controller.setEqualizesPanesOnDividerDoubleClick(false)
        doubleClickStagePoint(gridDividerPoint)
        if abs(chrome.gridAreas[0].frame.width - chrome.gridAreas[1].frame.width) <= 0.5 {
            failures.append("double-clicking a regular grid divider equalized its columns with the setting off")
        }
        controller.setEqualizesPanesOnDividerDoubleClick(true)
        doubleClickStagePoint(gridDividerPoint)
        if abs(chrome.gridAreas[0].frame.width - chrome.gridAreas[1].frame.width) > 0.5 {
            failures.append("double-clicking a regular grid divider did not equalize its columns")
        }
        guard chrome.stage.resizePaneBoundary(at: 0, edge: .right, by: 80) else {
            return failures + ["regular grid fixture could not restore an uneven column divider"]
        }
        chrome.layoutSubtreeIfNeeded()
        let contextMenuDividerPoint = NSPoint(
            x: (chrome.gridAreas[0].frame.maxX + chrome.gridAreas[1].frame.minX) / 2,
            y: chrome.stage.bounds.midY
        )
        guard let gridDividerMenu = menuAtStagePoint(contextMenuDividerPoint),
              let gridDividerItem = gridDividerMenu.item(withTitle: L("列を均等にする")),
              gridDividerItem.isEnabled,
              let action = gridDividerItem.action,
              NSApp.sendAction(action, to: gridDividerItem.target, from: gridDividerItem)
        else {
            return failures + ["right-clicking a regular grid divider did not offer column equalization"]
        }
        if abs(chrome.gridAreas[0].frame.width - chrome.gridAreas[1].frame.width) > 0.5 {
            failures.append("equalizing a regular grid divider did not restore equal column widths")
        }

        for size in [WorkspaceGridSize(columns: 2, rows: 1), .init(columns: 1, rows: 2), .init(columns: 2, rows: 2)] {
            controller.session.setGrid(size)
            let cells = controller.session.cells
            let pane = size.cellCount - 1
            guard let balanced = controller.session.targetFrames?(), balanced.count == size.cellCount else {
                return failures + ["missing regular grid targets"]
            }
            if size.columns > 1 { _ = chrome.stage.resizePaneBoundary(at: 0, edge: .right, by: 80) }
            if size.rows > 1 { _ = chrome.stage.resizePaneBoundary(at: 0, edge: .bottom, by: 50) }
            controller.syncIfVisible()
            guard controller.session.targetFrames?() != balanced,
                  let item = menu(for: pane)?.item(withTitle: equalizeTitle), item.isEnabled,
                  let action = item.action, NSApp.sendAction(action, to: item.target, from: item)
            else { return failures + ["an uneven \(size) could not be equalized from its displayed tab's menu"] }

            if controller.session.targetFrames?() != balanced || !cells.enumerated().allSatisfy({ index, id in
                guard let id, let window = ids.firstIndex(of: id) else { return false }
                return model.windows[window].frame == balanced[index]
            }) {
                failures.append("tab-menu equalization did not restore the panes and managed window frames in \(size)")
            }
            if controller.session.customLayout != nil || controller.session.cells != cells
                || menu(for: pane)?.item(withTitle: equalizeTitle)?.isEnabled != false {
                failures.append("equalizing \(size) changed the preset or assignments, or left the action enabled")
            }
        }
        return failures
    }

    /// Ratios from the grid selectors' right-click menus, tab menus and divider menus, and snapping divider drags.
    static func runPaneRatioChecks() -> [String] {
        var failures: [String] = []
        let model = Model(windowCount: 4)
        let controller = WorkspaceController(name: "Pane ratios", access: access(for: model))
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        guard let chrome = controller.window.contentView as? WorkspaceChromeView else {
            return ["pane ratio fixture could not find its chrome"]
        }
        controller.session.add(
            model.windows.map {
                WindowCandidate(element: $0.element, application: .current, title: "Pane ratio probe")
            }
        )
        let stage = chrome.stage
        func event(_ type: NSEvent.EventType, _ point: NSPoint, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: stage.convert(point, to: nil), modifierFlags: flags, timestamp: 0,
                windowNumber: controller.window.windowNumber, context: nil, eventNumber: 7, clickCount: 1, pressure: 1
            )!
        }
        func choose(_ title: String, in menu: NSMenu?, _ context: String) {
            menu?.update()
            guard let item = menu?.item(withTitle: title), item.isEnabled, let action = item.action,
                  NSApp.sendAction(action, to: item.target, from: item)
            else {
                failures.append("\(context) did not offer \(title)")
                return
            }
            chrome.layoutSubtreeIfNeeded()
        }
        func expect(_ lengths: [CGFloat], _ ratio: [CGFloat], _ context: String) {
            if !PaneRatio.matches(lengths, ratio) { failures.append("\(context): \(lengths) is not \(ratio)") }
            // The app does this on the next main-queue turn, which cannot run inside this check.
            controller.syncIfVisible()
            guard let targets = controller.session.targetFrames?() else { return }
            for (cell, id) in controller.session.cells.enumerated() {
                guard let id,
                      let index = controller.session.windows.firstIndex(where: { $0.id == id }) else { continue }
                if model.windows[index].frame != targets[cell] {
                    failures.append("\(context): the window in pane \(cell + 1) did not follow the ratio")
                }
            }
        }
        func widths(_ count: Int) -> [CGFloat] { chrome.gridAreas.prefix(count).map(\.frame.width) }
        func selectorMenu(_ selector: GridSelectorButton) -> NSMenu? {
            selector.menu(for: event(.rightMouseDown, .zero))
        }

        // One pane has no ratio, and the count menu itself must not change.
        let unsplit = selectorMenu(chrome.columnSelector)
        unsplit?.update()
        if unsplit?.items.count != 1 || unsplit?.items.first?.isEnabled != false {
            failures.append("the selector offered ratios for a single pane")
        }

        controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        chrome.layoutSubtreeIfNeeded()
        choose("70 : 30", in: selectorMenu(chrome.columnSelector), "the column selector")
        expect(widths(2), [70, 30], "two columns")
        if selectorMenu(chrome.columnSelector)?.item(withTitle: "70 : 30")?.state != .on {
            failures.append("the selector's menu did not check the current ratio")
        }
        choose("1 : 2", in: controller.activePaneMenu().item(withTitle: L("左右の比率"))?.submenu, "the pane menu")
        expect(widths(2), [1, 2], "two columns from the pane menu")

        controller.session.setGrid(WorkspaceGridSize(columns: 3, rows: 1))
        chrome.layoutSubtreeIfNeeded()
        choose("1 : 2 : 1", in: selectorMenu(chrome.columnSelector), "the column selector with three columns")
        expect(widths(3), [1, 2, 1], "three columns")
        stage.setRatio([50, 30, 20], along: .horizontal, containingPaneAt: 0)
        chrome.layoutSubtreeIfNeeded()
        expect(widths(3), [50, 30, 20], "a typed three-column ratio")
        // A divider's own menu moves only the panes beside it.
        let divider = NSPoint(
            x: (chrome.gridAreas[1].frame.maxX + chrome.gridAreas[2].frame.minX) / 2, y: stage.bounds.midY
        )
        choose("1 : 1", in: stage.menu(for: event(.rightMouseDown, divider)), "a grid divider")
        expect(widths(3), [50, 25, 25], "a divider among three columns")

        controller.session.setGrid(WorkspaceGridSize(columns: 1, rows: 3))
        chrome.layoutSubtreeIfNeeded()
        choose("2 : 1 : 1", in: selectorMenu(chrome.rowSelector), "the row selector")
        expect(chrome.gridAreas.map(\.frame.height), [2, 1, 1], "three rows")
        let rowDivider = NSPoint(
            x: stage.bounds.midX, y: (chrome.gridAreas[0].frame.minY + chrome.gridAreas[1].frame.maxY) / 2
        )
        choose("1 : 2", in: stage.menu(for: event(.rightMouseDown, rowDivider)), "a row divider")
        expect(chrome.gridAreas.map(\.frame.height), [1, 2, 1], "a divider among three rows")

        // Splitting a pane again nests the splits, but the selector shows and changes three columns.
        controller.session.setCustomLayout(.split(axis: .horizontal, weights: [1, 1], children: [
            .pane, .split(axis: .horizontal, weights: [1, 1], children: [.pane, .pane]),
        ]))
        chrome.layoutSubtreeIfNeeded()
        choose("1 : 1 : 1", in: selectorMenu(chrome.columnSelector), "the column selector with nested columns")
        expect(widths(3), [1, 1, 1], "nested columns")
        let nested = NSPoint(
            x: (chrome.gridAreas[1].frame.maxX + chrome.gridAreas[2].frame.minX) / 2, y: stage.bounds.midY
        )
        choose("2 : 1", in: stage.menu(for: event(.rightMouseDown, nested)), "a nested divider")
        expect(Array(widths(3).suffix(2)), [2, 1], "a nested divider")

        // The windows in front of the workspace take right-clicks on a narrow divider; the menu must still open.
        controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        controller.setPaneDividerWidth(4)
        controller.window.orderFront(nil)
        chrome.layoutSubtreeIfNeeded()
        controller.syncIfVisible()
        let rightClick = PaneDividerRightClick()
        var opened: NSMenu?
        rightClick.openMenu = { menu, _ in opened = menu }
        func screenPoint(_ point: NSPoint) -> NSPoint {
            controller.window.convertPoint(toScreen: stage.convert(point, to: nil))
        }
        let gap = screenPoint(NSPoint(x: chrome.gridAreas[0].frame.maxX + 2, y: stage.bounds.midY))
        let inPane = screenPoint(NSPoint(x: chrome.gridAreas[0].frame.midX, y: stage.bounds.midY))
        let paneWindow = controller.session.cells[0].flatMap { controller.session.managedByID[$0] }
            .flatMap { controller.session.windowNumber(of: $0) }
        if paneWindow == nil { failures.append("the pane's window has no window number") }
        for (name, window, start, end, opens) in [
            ("a pane window's edge", paneWindow, gap, gap, true),
            ("a window covering the divider", CGWindowID.max, gap, gap, false),
            ("the inside of a pane", paneWindow, inPane, inPane, false),
            ("a right-drag from the divider", paneWindow, gap, NSPoint(x: gap.x + 40, y: gap.y), false),
        ] {
            opened = nil
            rightClick.windowReceivingClick = { _, _ in window }
            rightClick.begin(at: start, controllers: [controller])
            rightClick.end(at: end)
            if (opened?.item(withTitle: "70 : 30") != nil) != opens {
                failures.append("a right-click on \(name) \(opens ? "did not open" : "opened") the divider menu")
            }
        }
        controller.setPaneDividerWidth(PaneLayout.dividerThickness)
        chrome.layoutSubtreeIfNeeded()

        // Drags are free by default, snap with the setting on, and are free again with Command held.
        for custom in [false, true] {
            for (snaps, flags, snapped) in [
                (false, NSEvent.ModifierFlags(), false), (true, [], true), (true, .command, false),
            ] {
                if custom {
                    controller.session.setCustomLayout(.grid(columnWeights: [1, 1], rowWeights: [1]))
                } else {
                    controller.session.setGrid(.single)
                    controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
                }
                chrome.layoutSubtreeIfNeeded()
                stage.setRatio([1, 1], along: .horizontal, containingPaneAt: 0)
                chrome.layoutSubtreeIfNeeded()
                controller.setSnapsPaneDividersToRatios(snaps)
                let total = widths(2).reduce(0, +)
                let start = NSPoint(
                    x: (chrome.gridAreas[0].frame.maxX + chrome.gridAreas[1].frame.minX) / 2, y: stage.bounds.midY
                )
                let end = NSPoint(x: start.x + total * 0.2 - 6, y: start.y)
                NSApp.postEvent(event(.leftMouseDragged, end, flags), atStart: false)
                NSApp.postEvent(event(.leftMouseUp, end, flags), atStart: false)
                stage.mouseDown(with: event(.leftMouseDown, start, flags))
                chrome.layoutSubtreeIfNeeded()
                let expected = total * 0.7 - (snapped ? 0 : 6)
                if abs(widths(2)[0] - expected) > 0.6 {
                    failures.append(
                        "dragging a divider (custom: \(custom), snaps: \(snaps), Command: \(!flags.isEmpty)) "
                            + "left \(widths(2)[0]) instead of \(expected)"
                    )
                }
            }
        }
        return failures
    }

    static func runReleaseNotesChecks() -> [String] {
        var failures: [String] = []
        let suite = "WindowDock.ReleaseNotesSmoke.\(UUID().uuidString)"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        guard let defaults = UserDefaults(suiteName: suite) else { return ["release notes fixture has no defaults"] }
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (name, mark) in [("1.1", ""), ("1.2", ""), ("1.3", "silent\n"), ("next", "")] {
                let text = mark + UILanguage.allCases.map { "## \($0.rawValue)\n- **Change** in \(name)\n" }.joined()
                try text.write(to: folder.appendingPathComponent("\(name).md"), atomically: true, encoding: .utf8)
            }
        } catch {
            return ["release notes fixture: \(error)"]
        }
        /// Launches a version and returns the versions its notes window shows, nil when none opens.
        func launch(_ version: String, local: Bool = false, enabled: Bool = true) -> [String]? {
            let presenter = ReleaseNotesPresenter(folder: folder)
            presenter.applicationLaunched(
                version: version, isLocalBuild: local, isEnabled: enabled, defaults: defaults
            )
            let active = NSApp.isActive
            presenter.showPending()
            defer { presenter.close() }
            if NSApp.isActive != active { failures.append("notes after an update activated WindowDock") }
            guard presenter.isShown else { return nil }
            if presenter.shownText.contains("**") || !presenter.shownText.contains("Change in") {
                failures.append("the notes were not formatted: \(presenter.shownText)")
            }
            return ["1.1", "1.2", "1.3", "next"].filter { presenter.shownText.contains("in \($0)\n") }
        }
        func expect(_ shown: [String]?, _ expected: [String]?, _ context: String) {
            if shown != expected { failures.append("\(context) showed \(String(describing: shown))") }
        }
        expect(launch("1.1", local: true), nil, "a local build")
        expect(launch("1.1"), nil, "a new user's first launch")
        expect(launch("1.1"), nil, "the same version again")
        expect(launch("1.3"), ["1.2", "1.3"], "an update that skipped a version")
        expect(launch("1.3"), nil, "the launch after the notes")
        defaults.set("1.2", forKey: ReleaseNotesPresenter.lastSeenKey)
        expect(launch("1.3"), nil, "an update with only small fixes")
        defaults.set("1.1", forKey: ReleaseNotesPresenter.lastSeenKey)
        expect(launch("1.2", enabled: false), nil, "an update with the setting off")
        expect(launch("1.2"), nil, "turning the setting on later")
        defaults.removeObject(forKey: ReleaseNotesPresenter.lastSeenKey)
        defaults.set(Data(), forKey: "lastWindows")
        expect(launch("1.2"), ["1.2"], "an update from a version without this feature")
        return failures
    }

    static func runPaneDividerWidthChecks() -> [String] {
        let suite = "WindowDock.PaneDividerWidthSmoke.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            return ["pane divider width fixture could not create isolated defaults"]
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        var failures: [String] = []
        let settings = PaneDividerWidthSettings(defaults: defaults)
        if settings.points != PaneLayout.dividerThickness {
            failures.append("pane divider width did not default to \(PaneLayout.dividerThickness) points")
        }
        if !settings.setPoints(20) || settings.points != 20 {
            failures.append("pane divider width setting did not persist")
        }
        if settings.setPoints(1) || settings.setPoints(33) || settings.points != 20 {
            failures.append("pane divider width accepted a value outside its range")
        }

        let model = Model(windowCount: 2)
        let controller = WorkspaceController(name: "Pane divider width", access: access(for: model))
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        guard let chrome = controller.window.contentView as? WorkspaceChromeView else {
            return failures + ["pane divider width fixture could not find its chrome"]
        }
        controller.window.setFrame(NSRect(x: 120, y: 140, width: 1000, height: 600), display: false)
        controller.session.add(
            model.windows.map {
                WindowCandidate(element: $0.element, application: .current, title: "Pane divider width probe")
            }
        )
        controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        chrome.layoutSubtreeIfNeeded()
        controller.syncIfVisible()
        func paneGap() -> CGFloat { chrome.gridAreas[1].frame.minX - chrome.gridAreas[0].frame.maxX }
        func windowGap() -> CGFloat {
            let frames = model.windows.map(\.frame).sorted { $0.minX < $1.minX }
            return frames[1].minX - frames[0].maxX
        }
        if abs(paneGap() - PaneLayout.dividerThickness) > 0.5 {
            failures.append("the default pane divider was \(paneGap()) points wide")
        }
        let defaultWindowGap = windowGap()
        controller.setPaneDividerWidth(settings.points)
        chrome.layoutSubtreeIfNeeded()
        if abs(paneGap() - 20) > 0.5 || controller.paneDividerWidth != 20 {
            failures.append("the configured pane divider was \(paneGap()) points wide instead of 20")
        }
        if abs(windowGap() - defaultWindowGap - (20 - PaneLayout.dividerThickness)) > 0.5 {
            failures.append("windows did not follow the wider divider: gap \(defaultWindowGap) → \(windowGap())")
        }
        controller.setPaneDividerWidth(1)
        if controller.paneDividerWidth != 20 {
            failures.append("a workspace applied a pane divider width outside the range")
        }

        guard chrome.stage.resizePaneBoundary(at: 0, edge: .right, by: 80) else {
            return failures + ["pane divider width fixture could not make its panes uneven"]
        }
        chrome.layoutSubtreeIfNeeded()
        // Past the default divider, but still on the wider one.
        let location = chrome.stage.convert(
            NSPoint(x: chrome.gridAreas[0].frame.maxX + 16, y: chrome.stage.bounds.midY), to: nil
        )
        let down = NSEvent.mouseEvent(
            with: .leftMouseDown, location: location, modifierFlags: [], timestamp: 0,
            windowNumber: controller.window.windowNumber, context: nil,
            eventNumber: 4, clickCount: 2, pressure: 1
        )!
        chrome.stage.mouseDown(with: down)
        if abs(chrome.gridAreas[0].frame.width - chrome.gridAreas[1].frame.width) > 0.5 {
            failures.append("double-clicking the wider divider did not equalize the panes")
        }
        return failures
    }

    static func runNestedPaneMinimumChecks() -> [String] {
        var failures: [String] = []
        let model = Model(windowCount: 2)
        model.windows.forEach { $0.minimumSize.width = 600 }
        let controller = WorkspaceController(name: "Pane minimum limits", access: access(for: model))
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        controller.window.setFrame(NSRect(x: 120, y: 140, width: 900, height: 600), display: false)
        controller.session.onMessage = { model.notices.append($0) }
        controller.session.add(
            model.windows.map {
                WindowCandidate(element: $0.element, application: .current, title: "Minimum size probe")
            }
        )
        // The first attempted fit learns app minimum sizes, which are not exposed by every app through AX.
        controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        guard controller.session.cells.count == 1 else {
            return ["minimum-size fixture did not learn the apps' width constraints"]
        }
        guard let appName = NSRunningApplication.current.localizedName, !appName.isEmpty else {
            return ["minimum-size fixture has no application name"]
        }
        let warning = model.notices.last?.text ?? ""
        if !warning.contains("1×1") || warning.components(separatedBy: appName).count != 2 {
            failures.append("the 1×1 fallback did not name the constraining app exactly once")
        }
        let menu = controller.activePaneMenu()
        menu.update()
        let horizontal = menu.items.first { $0.title.contains(L("左右に分割")) }
        if horizontal?.isEnabled != false || horizontal?.title.contains(appName) != true
            || menu.item(withTitle: L("上下に分割"))?.isEnabled != true
        {
            failures.append("known width minimums did not identify the app on just the blocked split direction")
        }
        let cells = controller.session.cells
        model.operations.removeAll()
        model.notices.removeAll()
        controller.session.splitPane(at: 0, axis: .horizontal)
        if controller.session.cells != cells || !model.operations.isEmpty || model.notices.last?.needsAttention != true
            || model.notices.last?.text.contains(appName) != true
        {
            failures.append("a blocked minimum-size split changed windows or failed without a notice")
        }
        controller.window.setFrame(NSRect(x: 120, y: 140, width: 1400, height: 600), display: false)
        let expandedMenu = controller.activePaneMenu()
        expandedMenu.update()
        guard let item = expandedMenu.item(withTitle: L("左右に分割")), item.isEnabled,
              let action = item.action, NSApp.sendAction(action, to: item.target, from: item)
        else {
            return failures + ["enlarging the workspace did not re-enable a split that now fits"]
        }
        if controller.session.cells.count != 2 {
            failures.append("a re-enabled split failed to fit the windows at their known minimum sizes")
        }

        // A window can also reject just its requested position, without contributing any minimum size.
        let (positionSession, positionModel) = fixture(registering: [0, 1])
        positionSession.targetFrames = {
            [0: positionModel.target, 1: positionModel.target.offsetBy(dx: positionModel.target.width + 8, dy: 0)]
        }
        positionModel.windows[0].fullScreen = true // Simulates a window that ignores position changes.
        positionSession.setSplit(true)
        let positionWarning = positionModel.notices.last?.text ?? ""
        if positionSession.isSplit || !positionWarning.contains(appName) || !positionWarning.contains("1×1") {
            failures.append("a rejected window position lost the app's name after returning to 1×1")
        }

        let (terminalSession, terminalModel) = fixture(registering: [0], windowCount: 1)
        terminalModel.windows[0].sizeIncrement = CGSize(width: 8, height: 16)
        terminalSession.splitPane(at: 0, axis: .horizontal)
        if !terminalSession.isSplit || terminalSession.customLayout?.paneCount != 2 {
            failures.append("small text-grid size rounding was mistaken for a minimum that blocks splitting")
        }
        return failures
    }

    static func runTransferChecks() -> [String] {
        var failures: [String] = []
        let (source, model) = fixture()
        let (destination, _) = fixture(registering: [3], sharedModel: model)
        let transferred = source.windows[2]
        let target = CGRect(x: 1200, y: 120, width: 800, height: 600)
        destination.targetFrames = { [0: target] }
        var observedDuplicate = false
        source.onChange = {
            if source.contains(transferred.candidate) && destination.contains(transferred.candidate) {
                observedDuplicate = true
            }
        }
        if !source.transferWindow(transferred.id, to: destination, at: 0) || source.contains(transferred.candidate)
            || destination.windows.first?.id != transferred.id || destination.selectedID != transferred.id
            || observedDuplicate
        {
            failures.append(
                "cross-workspace transfer lost identity, insertion position, selection, or unique ownership"
            )
        }
        if model.windows[2].frame != target || model.windows[2].minimized
            || destination.windows.first?.originalFrame != transferred.originalFrame
            || destination.windows.first?.originallyMinimized != transferred.originallyMinimized
        {
            failures.append("transfer did not align the window or preserve its original restoration state")
        }
        let originalSourceIDs = source.windows.map(\.id)
        let originalDestinationIDs = destination.windows.map(\.id)
        if source.transferWindow(source.windows[0].id, to: destination, at: -1)
            || source.windows.map(\.id) != originalSourceIDs || destination.windows.map(\.id) != originalDestinationIDs
        {
            failures.append("invalid transfer modified window ownership")
        }
        if !destination.remove(transferred.id) || model.windows[2].frame != transferred.originalFrame
            || model.windows[2].minimized != transferred.originallyMinimized
        {
            failures.append("releasing a transferred tab did not restore its pre-registration state")
        }
        source.setSplit(true)
        destination.setSplit(true)
        destination.targetFrames = { [0: target, 1: target.offsetBy(dx: 800, dy: 0)] }
        let splitID = source.windows[0].id
        if !source.transferWindow(splitID, to: destination, cell: 1) || source.cells.contains(splitID)
            || destination.cells[1] != splitID || destination.activeCell != 1 || source.windows.count != 1
        {
            failures.append("pane transfer failed to reconcile the source or select the destination pane")
        }
        let (empty, _) = fixture(registering: [], sharedModel: model)
        let lastID = source.windows[0].id
        if !source.transferWindow(lastID, to: empty) || !source.windows.isEmpty || source.cells != [nil]
            || empty.selectedID != lastID
        {
            failures.append("detaching the last tab did not leave an empty source and a selected destination")
        }
        return failures
    }

    static func runWorkspaceMergeChecks() -> [String] {
        var failures: [String] = []
        let (source, model) = fixture()
        let startPage = UUID()
        source.newTab(id: startPage)
        let (destination, _) = fixture(registering: [3], sharedModel: model)
        let targets: [Int: CGRect] = [
            0: CGRect(x: 1200, y: 120, width: 400, height: 600), 1: CGRect(x: 1600, y: 120, width: 400, height: 600),
        ]
        destination.setSplit(true)
        destination.targetFrames = { targets }
        let kept = destination.windows[0].id
        let moved = source.windows
        var observedDuplicate = false
        for session in [source, destination] {
            session.onChange = {
                if moved.contains(where: { source.contains($0.candidate) && destination.contains($0.candidate) }) {
                    observedDuplicate = true
                }
            }
        }
        if destination.absorbWindows(from: source) != 3 || observedDuplicate || !source.windows.isEmpty
            || source.tabIDs != [startPage] || destination.tabIDs != [kept] + moved.map(\.id)
        {
            failures.append("merging workspaces lost windows, kept start pages, or briefly shared ownership")
        }
        if destination.cells != [kept, moved[0].id] || destination.selectedID != kept {
            failures
                .append("merging changed the shown window instead of only filling the empty pane: \(destination.cells)")
        }
        if model.windows[0].frame != targets[1] || model.windows[1].frame != targets[0]
            || model.windows[2].frame != targets[0]
        {
            failures.append("merged windows were not aligned to the destination's panes")
        }
        if destination.windows.dropFirst().map(\.originalFrame) != moved.map(\.originalFrame)
            || destination.absorbWindows(from: source) != 0
            || !destination.remove(moved[2].id) || model.windows[2].frame != moved[2].originalFrame
        {
            failures.append("merged windows lost their original frames or a repeated merge moved windows again")
        }

        let first = WorkspaceController(name: "Merge 1")
        let second = WorkspaceController(name: "Merge 2")
        defer {
            first.quitting = true
            second.quitting = true
            first.window.orderOut(nil)
            second.window.orderOut(nil)
        }
        first.autoGroupBundleIDs = ["com.example.a", "com.example.b"]
        second.autoGroupBundleIDs = ["com.example.b", "com.example.c"]
        first.absorbWorkspaces([first, second])
        if first.autoGroupBundleIDs != ["com.example.a", "com.example.b", "com.example.c"] {
            failures
                .append(
                    "merging workspaces did not combine their automatically added apps: \(first.autoGroupBundleIDs)"
                )
        }
        return failures
    }

    static func runRegisteredWindowDragChecks() -> [String] {
        var failures: [String] = []
        let (source, model) = fixture(registering: [0])
        let (other, _) = fixture(registering: [1], sharedModel: model)
        let registered = source.windows.map(\.candidate) + other.windows.map(\.candidate)
        let candidate = source.windows[0].candidate
        let pid = candidate.application.processIdentifier
        let windowNumbers: [CGWindowID] = [80, 84, 81]
        var lookups = 0
        let windowID: (AXUIElement) -> CGWindowID? = { element in
            lookups += 1
            return (try? model.index(of: element)).map { windowNumbers[$0] }
        }
        // A moving window's AX frame lags behind the WindowServer, so frame matching cannot identify it.
        var resolutions = 0
        let laggingFrame: (WindowServerWindow) throws -> WindowCandidate = { _ in
            resolutions += 1
            throw InjectedFailure()
        }
        var registration = WorkspaceWindowDragRegistration()
        for offset in [CGFloat(0), 100, 200] {
            let moved = WindowServerWindow(id: 80, processID: pid, frame: model.target.offsetBy(dx: offset, dy: 0))
            if !registration.isRegistered(moved, among: registered, windowID: windowID, resolve: laggingFrame) {
                failures.append("a registered window was offered for ordinary dragging into a workspace")
            }
        }
        if !registration.isRegistered(
            WindowServerWindow(id: 84, processID: pid, frame: model.target),
            among: registered, windowID: windowID, resolve: laggingFrame
        )
        {
            failures.append("a window registered in another workspace was not suppressed")
        }
        for offset in [CGFloat(0), 100, 200] {
            let sibling = WindowServerWindow(id: 90, processID: pid, frame: model.target.offsetBy(dx: offset, dy: 40))
            if registration.isRegistered(sibling, among: registered, windowID: windowID, resolve: laggingFrame) {
                failures.append(
                    "an unregistered window was not droppable while another window of its app was registered"
                )
                break
            }
        }
        if resolutions != 0 {
            failures.append("drag identification fell back to frame matching although window numbers were available")
        }
        if lookups != registered.count {
            failures.append("registered window numbers were looked up again during one drag: \(lookups)")
        }
        let sibling = WindowCandidate(
            element: model.windows[2].element, application: .current, title: "Newly registered"
        )
        if !registration.isRegistered(
            WindowServerWindow(id: 81, processID: pid, frame: model.target),
            among: registered + [sibling], windowID: windowID, resolve: laggingFrame
        )
        {
            failures.append("drag identification did not notice newly registered ownership")
        }
        let unrelated = WindowServerWindow(id: 82, processID: pid + 1, frame: model.target)
        if registration.isRegistered(unrelated, among: registered, windowID: windowID, resolve: laggingFrame) {
            failures.append("an app with no registered windows was suppressed")
        }
        registration.reset()
        lookups = 0
        _ = registration.isRegistered(
            WindowServerWindow(id: 90, processID: pid, frame: model.target),
            among: registered, windowID: windowID, resolve: laggingFrame
        )
        if lookups != registered.count {
            failures.append("resetting the drag did not discard cached window numbers")
        }

        // Without window numbers, frames identify the window once it can be matched.
        let unavailable: (AXUIElement) -> CGWindowID? = { _ in nil }
        registration.reset()
        resolutions = 0
        let resolve: (WindowServerWindow) throws -> WindowCandidate = { _ in
            resolutions += 1
            return candidate
        }
        for offset in [CGFloat(0), 100, 200] {
            let moved = WindowServerWindow(id: 80, processID: pid, frame: model.target.offsetBy(dx: offset, dy: 0))
            if !registration.isRegistered(moved, among: registered, windowID: unavailable, resolve: resolve) {
                failures.append("frame fallback did not suppress a registered window")
            }
        }
        if resolutions != 1 {
            failures.append("frame fallback repeated AX resolution while moving: \(resolutions)")
        }
        registration.reset()
        resolutions = 0
        for offset in [CGFloat(0), 100, 200] {
            let moved = WindowServerWindow(id: 90, processID: pid, frame: model.target.offsetBy(dx: offset, dy: 40))
            if registration.isRegistered(moved, among: registered, windowID: unavailable, resolve: laggingFrame) {
                failures.append("a window whose moving frame could not be matched was not droppable")
            }
        }
        if resolutions != 1 {
            failures.append("an unmatched moving frame was resolved again on every sample: \(resolutions)")
        }
        return failures
    }

    /// Drags an unregistered window of an app whose other window is already in a workspace onto the tab bar.
    static func runExternalWindowDropChecks() -> [String] {
        let model = Model(windowCount: 2)
        let controller = WorkspaceController(name: "Window drop", access: access(for: model))
        let window = controller.window
        defer {
            controller.hideWindowDropTarget()
            controller.quitting = true
            window.orderOut(nil)
        }
        guard let chrome = window.contentView as? WorkspaceChromeView,
              let screen = NSScreen.screens.first
        else { return ["window drop fixture could not find its content or screen"] }
        window.setFrame(NSRect(x: 200, y: 160, width: 900, height: 600), display: true)
        controller.session.add(
            WindowCandidate(element: model.windows[0].element, application: .current, title: "Registered")
        )
        // Drop targets are hit-tested like clicks; keep other apps' windows from covering the fixture.
        window.level = .floating
        window.orderFrontRegardless()
        chrome.layoutSubtreeIfNeeded()
        let pid = ProcessInfo.processInfo.processIdentifier
        let registeredNumber: CGWindowID = 9_000_001
        let draggedNumber: CGWindowID = 9_000_002
        let workspace = WindowServerWindow(
            id: CGWindowID(window.windowNumber), processID: pid,
            frame: WindowGeometry.accessibilityRect(from: window.frame, primaryScreenTop: screen.frame.maxY)
        )
        let drop = window.convertPoint(
            toScreen: chrome.addButton.convert(
                NSPoint(x: chrome.addButton.bounds.midX, y: chrome.addButton.bounds.midY), to: nil
            )
        )
        guard controller.acceptsWindowDrop(at: drop) else {
            return ["window drop fixture's tab bar did not accept drops"]
        }
        let axDrop = CGPoint(x: drop.x, y: screen.frame.maxY - drop.y)
        // Let the WindowServer apply the ordering before hit-testing it.
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        // The dragged window starts outside the workspace and is grabbed 40 points into its titlebar.
        let start = CGRect(x: workspace.frame.maxX + 60, y: workspace.frame.minY + 40, width: 500, height: 400)
        let grab = CGPoint(x: start.minX + 40, y: start.minY + 10)
        let moved = start.offsetBy(dx: axDrop.x - grab.x, dy: axDrop.y - grab.y)

        // Tools such as Accessibility Inspector cover the screen with a transparent, click-through overlay window.
        let overlay = NSWindow(
            contentRect: window.frame, styleMask: .borderless, backing: .buffered, defer: false
        )
        overlay.isReleasedWhenClosed = false
        overlay.backgroundColor = .clear
        overlay.isOpaque = false
        overlay.ignoresMouseEvents = true
        overlay.level = .screenSaver
        defer { overlay.orderOut(nil) }
        let overlayWindow = WindowServerWindow(
            id: 9_000_003, processID: pid, frame: workspace.frame, layer: Int(CGWindowLevelForKey(.screenSaverWindow))
        )

        func run(
            dragging number: CGWindowID, windowID: @escaping (AXUIElement) -> CGWindowID?,
            releaseOutside: Bool = false, coveredByOverlay: Bool = false
        ) -> (
            shownBeforeHover: Bool, shown: Bool, finished: Bool
        ) {
            let coordinator = WorkspaceWindowDrop { [controller] }
            var pointer = WorkspaceWindowDrop.Pointer(location: .zero, buttonDown: false)
            var frame = start
            var finished: [WorkspaceController] = []
            var finishedIndex: Int?
            coordinator.pointer = { pointer }
            coordinator.windows = {
                [WindowServerWindow(id: number, processID: pid, frame: frame)]
                    + (coveredByOverlay ? [overlayWindow] : []) + [workspace]
            }
            // The harness owns both fake windows, so only the workspace must not count as its own app.
            coordinator.ownPID = -1
            coordinator.isRegularApplication = { _ in true }
            coordinator.windowID = windowID
            coordinator.resolve = { _ in throw InjectedFailure() }
            coordinator.finish = { target, _, _, index in
                finished.append(target)
                finishedIndex = index
            }
            func sample(_ point: CGPoint, down: Bool) {
                pointer = .init(location: NSPoint(x: point.x, y: screen.frame.maxY - point.y), buttonDown: down)
                coordinator.poll()
            }
            sample(grab, down: false)
            sample(grab, down: true)
            frame = start.offsetBy(dx: 30, dy: 0)
            sample(CGPoint(x: grab.x + 30, y: grab.y), down: true)
            let shownBeforeHover = chrome.windowDropPanel?.isVisible == true && chrome.windowDropPreview == nil
            if releaseOutside {
                sample(CGPoint(x: grab.x + 30, y: grab.y), down: false)
                return (shownBeforeHover, chrome.windowDropPanel?.isVisible == true, !finished.isEmpty)
            }
            frame = moved
            sample(axDrop, down: true)
            let shown = chrome.windowDropPanel?.isVisible == true || chrome.windowDropPreview != nil
            sample(axDrop, down: false)
            return (shownBeforeHover, shown, finished.count == 1 && finished.first === controller && finishedIndex == 1)
        }

        var failures: [String] = []
        let numbers: (AXUIElement) -> CGWindowID? = { element in
            CFEqual(element, model.windows[0].element) ? registeredNumber : nil
        }
        let sibling = run(dragging: draggedNumber, windowID: numbers)
        if sibling.shownBeforeHover {
            failures.append("a dragged window showed the tab bar before reaching the workspace")
        }
        if !sibling.shown {
            failures.append(
                "dragging an unregistered window over the tab bar showed no drop target when another window of its app was registered"
            )
        }
        if !sibling.finished {
            failures.append(
                "releasing an unregistered window on the tab bar did not add it when another window of its app was registered"
            )
        }
        let outside = run(dragging: draggedNumber, windowID: numbers, releaseOutside: true)
        if outside.shownBeforeHover || outside.shown || outside.finished {
            failures.append("a drag released outside the workspace did not dismiss its tab bar")
        }
        if chrome.windowDropPanel?.isVisible == true || chrome.windowDropPreview != nil {
            failures.append("the drop target stayed visible after release")
        }
        let fallback = run(dragging: draggedNumber, windowID: { _ in nil })
        if !fallback.shown || !fallback.finished {
            failures.append("a window whose moving frame could not be matched was not added: \(fallback)")
        }
        let registered = run(dragging: registeredNumber, windowID: numbers)
        if registered.shownBeforeHover || registered.shown || registered.finished {
            failures.append("dragging an already registered window offered it for addition: \(registered)")
        }
        overlay.orderFrontRegardless()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        let onScreen = (CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], CGWindowID(window.windowNumber))
            as? [[String: Any]] ?? []).contains { $0[kCGWindowNumber as String] as? Int == overlay.windowNumber }
        if !onScreen { failures.append("the click-through overlay fixture was not above the workspace") }
        let covered = run(dragging: draggedNumber, windowID: numbers, coveredByOverlay: true)
        overlay.orderOut(nil)
        if !covered.shown || !covered.finished {
            failures.append("a click-through overlay above the workspace blocked dropping a window: \(covered)")
        }
        return failures
    }

    static func runKeyboardFocusChecks() -> [String] {
        var failures: [String] = []
        let (session, model) = fixture()
        let applications = [AXUIElementCreateApplication(800_001), AXUIElementCreateApplication(800_002)]
        var steps: [String] = []
        let setAttribute: (AXUIElement, String, CFTypeRef) throws -> Void = { element, attribute, _ in
            if attribute == kAXFrontmostAttribute {
                steps.append("all-windows \(applications.firstIndex { CFEqual($0, element) } ?? -1)")
            }
        }
        do {
            for index in [0, 1, 2, 0] {
                steps = []
                try WindowAccess.focus(
                    model.windows[index].element, applicationElement: applications[index == 2 ? 1 : 0],
                    setAttribute: setAttribute,
                    raiseWindow: { steps.append("raise \(try model.index(of: $0))") },
                    activateFrontWindowOnly: {
                        steps.append("front-only")
                        return true
                    }
                )
                // Activating the whole app would bring its unregistered windows above other apps too.
                if steps != ["raise \(index)", "front-only", "raise \(index)"] {
                    failures.append("tab focus did not bring only window \(index) forward: \(steps)")
                }
            }
            steps = []
            try WindowAccess.focus(
                model.windows[2].element, applicationElement: applications[1], setAttribute: setAttribute,
                raiseWindow: { steps.append("raise \(try model.index(of: $0))") },
                activateFrontWindowOnly: {
                    steps.append("front-only")
                    return false
                }
            )
            if steps != ["raise 2", "front-only", "all-windows 1", "raise 2"] {
                failures.append("unavailable front-window-only activation did not fall back to AXFrontmost: \(steps)")
            }
            steps = []
            do {
                try WindowAccess.focus(
                    model.windows[2].element, applicationElement: applications[1],
                    setAttribute: { _, attribute, _ in
                        if attribute == kAXFrontmostAttribute { throw InjectedFailure() }
                    },
                    raiseWindow: { steps.append("raise \(try model.index(of: $0))") },
                    activateFrontWindowOnly: { false }
                )
                failures.append("application activation failure did not propagate")
            } catch is InjectedFailure {
            }
            if steps != ["raise 2"] { failures.append("failed application activation still raised after activation") }
        } catch {
            failures.append("keyboard focus operation failed: \(error.localizedDescription)")
        }
        session.cycle(1)
        session.cycle(1)
        session.cycle(-1)
        if model.focusedWindows != [0, 1, 0] {
            failures.append("forward and reverse keyboard cycling did not focus the selected tab")
        }
        model.failedFocuses.insert(1)
        session.cycle(1)
        if model.notices.last?.needsAttention != true {
            failures.append("keyboard focus failure was not reported to the user")
        }
        return failures
    }

    static func runWindowInsertionChecks() -> [String] {
        var failures: [String] = []
        for insertion in [0, 1, 3] {
            let (session, model) = fixture()
            let originals = session.windows.map(\.id)
            let candidate = WindowCandidate(element: model.windows[3].element, application: .current, title: "Inserted")
            session.add(candidate, originalFrame: model.windows[3].originalFrame, at: insertion)
            guard let inserted = session.windows.first(where: { $0.candidate.isSameWindow(as: candidate) }) else {
                failures.append("window addition at an insertion line failed")
                continue
            }
            var expected = originals
            expected.insert(inserted.id, at: insertion)
            if session.windows.map(\.id) != expected || session.selectedID != inserted.id {
                failures.append("a new window was not inserted and selected at the indicated position")
            }
            if !session.remove(inserted.id) || model.windows[3].frame != model.windows[3].originalFrame {
                failures.append("inserting a window changed its original restoration geometry")
            }
        }
        let (session, model) = fixture()
        let originals = session.windows.map(\.id)
        session.add(WindowCandidate(element: model.windows[3].element, application: .current, title: "Invalid"), at: -1)
        if session.windows.map(\.id) != originals || model.notices.last?.needsAttention != true {
            failures.append("an invalid insertion position changed the session or failed silently")
        }
        return failures
    }

    static func runTitlebarFocusChecks() -> [String] {
        let model = Model(windowCount: 2)
        let controller = WorkspaceController(name: "Titlebar focus", access: access(for: model))
        let window = controller.window
        defer {
            controller.quitting = true
            window.orderOut(nil)
        }
        guard let chrome = window.contentView as? WorkspaceChromeView,
              let screen = NSScreen.screens.first
        else { return ["titlebar focus fixture could not find its content or screen"] }
        func settle(_ seconds: TimeInterval = 0.5, until condition: () -> Bool = { false }) {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition(), Date() < deadline {
                if let event = NSApp.nextEvent(
                    matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true
                )
                {
                    NSApp.sendEvent(event)
                }
            }
        }
        window.setFrame(NSRect(x: 160, y: 180, width: 900, height: 600), display: true)
        controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        controller.session.add(
            model.windows.map {
                WindowCandidate(element: $0.element, application: .current, title: "Focus probe")
            }
        )
        controller.bringToFront()
        settle()
        guard NSApp.isActive, window.isKeyWindow else {
            return ["titlebar focus fixture did not become active and key"]
        }
        guard
            let dragSpace = chrome.subviews.flatMap(\.subviews).compactMap({ $0 as? NSStackView })
                .flatMap(\.arrangedSubviews).first(where: { $0.toolTip == L("ドラッグして移動 / ダブルクリックで最大化") })
        else { return ["titlebar focus fixture could not find the toolbar drag area"] }
        var failures: [String] = []
        if !model.focusedWindows.isEmpty {
            failures.append("making the workspace key stole focus before any titlebar gesture")
        }
        func gesture(at point: NSPoint, delta: NSSize) -> Bool {
            guard
                let down = NSEvent.mouseEvent(
                    with: .leftMouseDown, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1
                )
            else { return false }
            let start = window.convertPoint(toScreen: point)
            let types: [CGEventType] = delta == .zero ? [.leftMouseUp] : [.leftMouseDragged, .leftMouseUp]
            let events = types.compactMap { type -> NSEvent? in
                guard
                    let event = CGEvent(
                        mouseEventSource: nil, mouseType: type,
                        mouseCursorPosition: CGPoint(
                            x: start.x + delta.width, y: screen.frame.maxY - start.y - delta.height
                        ),
                        mouseButton: .left
                    )
                else { return nil }
                return NSEvent(cgEvent: event)
            }
            guard events.count == types.count else { return false }
            // Queue only in this app, without moving the system pointer or clicking another app.
            for event in events { NSApp.postEvent(event, atStart: false) }
            window.sendEvent(down)
            return true
        }
        let barPoint = dragSpace.convert(NSPoint(x: dragSpace.bounds.midX, y: dragSpace.bounds.midY), to: nil)
        let gestures: [(String, NSPoint, NSSize)] = [
            ("titlebar click", barPoint, .zero),
            ("titlebar click while already key", barPoint, .zero),
            ("titlebar drag", barPoint, NSSize(width: 20, height: 10)),
            ("resize grip", NSPoint(x: chrome.bounds.maxX - 12, y: 12), NSSize(width: 20, height: -10)),
        ]
        for (label, point, delta) in gestures {
            model.focusedWindows.removeAll()
            guard gesture(at: point, delta: delta) else {
                failures.append("\(label): could not create mouse events")
                continue
            }
            if !model.focusedWindows.isEmpty {
                failures.append("\(label): handed off focus before mouse tracking returned")
            }
            settle()
            // Each visible pane's window comes above other apps, and the selected one keeps focus.
            if model.focusedWindows != [0, 1] {
                failures.append(
                    "\(label): selected pane was not focused on release; another activation click is needed: "
                        + "\(model.focusedWindows) (active \(NSApp.isActive), key \(window.isKeyWindow), "
                        + "frontmost \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"))"
                )
            }
        }

        // A pending handoff must not steal focus from a window opened before it runs.
        model.focusedWindows.removeAll()
        if !gesture(at: barPoint, delta: .zero) { failures.append("could not create interrupted titlebar click") }
        let other = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 300, height: 200),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        other.isReleasedWhenClosed = false
        defer { other.close() }
        other.makeKeyAndOrderFront(nil)
        settle()
        window.makeKeyAndOrderFront(nil)
        settle()
        if !model.focusedWindows.isEmpty {
            failures.append("a stale titlebar handoff stole focus after another window became key")
        }

        // Clicks on an inactive workspace. The click is handled before WindowDock's activation arrives.
        let helper: ActivationHelperProcess
        switch ActivationHelperProcess.launch() {
        case .success(let launched): helper = launched
        case .failure(let failure): return failures + [failure.message]
        }
        defer { helper.terminate() }
        settle(0.5)
        // NSApp.deactivate() does not give up activation, so another app takes it.
        func deactivate() -> Bool {
            if NSApp.isActive {
                _ = WindowAccess.activateFrontWindowOnly(helper.pid)
                settle(2) { !NSApp.isActive }
            }
            return !NSApp.isActive
        }
        if deactivate() {
            model.focusedWindows.removeAll()
            if !gesture(at: barPoint, delta: .zero) { failures.append("could not create inactive titlebar click") }
            settle(0.3)
            if !model.focusedWindows.isEmpty {
                failures.append("inactive titlebar click handed off focus before WindowDock was active")
            }
            // Stands in for the click, which lets WindowDock activate itself.
            helper.send("yield \(ProcessInfo.processInfo.processIdentifier)")
            settle(0.3)
            controller.bringToFront()
            settle(2) { NSApp.isActive && window.isKeyWindow && !model.focusedWindows.isEmpty }
            settle(0.2)
            if model.focusedWindows != [0, 1] {
                failures.append(
                    "titlebar click on an inactive workspace left only the frame in front once WindowDock became active; another click is needed: \(model.focusedWindows)"
                )
            }
        } else {
            failures.append("titlebar focus fixture could not deactivate WindowDock")
        }
        let paneArea = chrome.gridAreas[0]
        let panePoint = paneArea.convert(NSPoint(x: paneArea.bounds.midX, y: paneArea.bounds.midY), to: nil)
        let tabButtons = chrome.tabs.arrangedSubviews.compactMap {
            ($0 as? WorkspaceTabGroup)?.arrangedSubviews.compactMap { $0 as? WorkspaceTabButton }.first
        }
        if let tab = tabButtons.first(where: { $0.tag == 0 }) {
            let tabPoint = tab.convert(NSPoint(x: tab.bounds.midX, y: tab.bounds.midY), to: nil)
            for (label, point) in [("pane", panePoint), ("tab", tabPoint)] {
                controller.session.select(controller.session.windows[1].id)
                guard deactivate() else {
                    failures.append("titlebar focus fixture could not deactivate WindowDock before a \(label) click")
                    continue
                }
                model.focusedWindows.removeAll()
                if !gesture(at: point, delta: .zero) { failures.append("could not create inactive \(label) click") }
                settle(1) { !model.focusedWindows.isEmpty }
                // A pane does not track the mouse; deliver its queued mouse-up before the next click.
                settle(0.3)
                if model.focusedWindows != [0] {
                    failures.append(
                        "the first click on a \(label) of an inactive workspace did not focus its window: \(model.focusedWindows)"
                    )
                }
            }
        } else {
            failures.append("titlebar focus fixture could not find its first tab")
        }
        return failures
    }

    static func runConstraintNoticeChecks() -> [String] {
        var failures: [String] = []
        let (session, model) = fixture()
        let ids = session.windows.map(\.id)
        model.windows[0].minimumSize.width = model.target.width + 100
        model.target.size.width -= 10
        session.sync()
        if model.notices.last?.needsAttention == true {
            failures.append("hidden constrained window showed a size warning")
        }
        session.select(ids[0])
        if model.notices.last?.needsAttention != true {
            failures.append("selected constrained window did not show a size warning")
        }
        let constrainedStart = Date()
        for _ in 0 ..< 3 {
            model.target.origin.x += 1
            session.sync()
        }
        if Date().timeIntervalSince(constrainedStart) > 0.2 {
            failures.append("a window at its known minimum size stalled every workspace sync")
        }
        model.windows[0].minimumSize = .zero
        for _ in 0 ..< 3 {
            model.target.origin.x += 1
            session.sync()
            if model.notices.last?.needsAttention != true {
                failures.append("repeated synchronization cleared the selected tab's warning")
                break
            }
        }
        session.select(ids[2])
        if model.notices.last?.needsAttention == true {
            failures.append("switching to an unconstrained tab did not clear the warning")
        }
        session.select(ids[0])
        if model.notices.last?.needsAttention != true {
            failures.append("returning to the constrained tab did not restore its warning")
        }
        RunLoop.current.run(until: Date().addingTimeInterval(3.2))
        if model.notices.last?.needsAttention == true {
            failures.append("a window that stayed fitted did not clear its warning")
        }

        model.windows[0].minimumSize.width = model.target.width + 100
        model.target.size.width -= 1
        session.sync()
        model.windows[0].minimumSize = .zero
        model.target.origin.x += 1
        session.sync()
        RunLoop.current.run(until: Date().addingTimeInterval(1.6))
        model.windows[0].minimumSize.width = model.target.width + 100
        model.target.size.width -= 1
        session.sync()
        model.windows[0].minimumSize = .zero
        model.target.origin.x += 1
        session.sync()
        RunLoop.current.run(until: Date().addingTimeInterval(1.6))
        if model.notices.last?.needsAttention != true {
            failures.append("a renewed mismatch did not restart the warning recovery delay")
        }
        RunLoop.current.run(until: Date().addingTimeInterval(1.6))
        if model.notices.last?.needsAttention == true {
            failures.append("a warning did not clear after the restarted recovery delay")
        }

        model.windows[0].minimumSize.width = model.target.width + 100
        model.target.size.width -= 1
        session.sync()
        model.windows[0].minimumSize = .zero
        model.target.origin.x += 1
        session.sync()
        model.windows[0].frame.origin.x += 50
        RunLoop.current.run(until: Date().addingTimeInterval(3.2))
        if model.notices.last?.needsAttention != true {
            failures.append("a warning cleared without checking the current window frame")
        }
        session.sync()
        RunLoop.current.run(until: Date().addingTimeInterval(3.2))
        if model.notices.last?.needsAttention == true {
            failures.append("a warning did not clear after the displaced window was refitted")
        }
        model.windows[0].minimumSize.width = model.target.width + 100
        model.target.size.width -= 1
        session.sync()
        model.windows[0].minimumSize = .zero
        model.target.origin.x += 1
        session.sync()
        model.notices.append(.attention("Another problem"))
        RunLoop.current.run(until: Date().addingTimeInterval(3.2))
        if model.notices.last?.text != "Another problem" {
            failures.append("clearing a fit warning replaced an unrelated notice")
        }

        let (settlingSession, settlingModel) = fixture(registering: [0], windowCount: 1)
        settlingModel.windows[0].minimumSize.width = settlingModel.target.width + 100
        settlingModel.target.size.width -= 1
        settlingSession.sync()
        settlingModel.windows[0].frame = settlingModel.target
        RunLoop.current.run(until: Date().addingTimeInterval(3.2))
        if settlingModel.notices.last?.needsAttention != true {
            failures.append("a window that settled without a sync cleared its warning too soon")
        }
        RunLoop.current.run(until: Date().addingTimeInterval(3.2))
        if settlingModel.notices.last?.needsAttention == true {
            failures.append("a window that settled without a sync kept its warning")
        }
        return failures
    }

    /// A hidden tab that can't shrink to its pane, like a PowerPoint window behind the shown tab, must not hold the pane
    /// open: the shown tab's pane still narrows, and the hidden window waits inside the panes at its own size.
    static func runHiddenTabMinimumChecks() -> [String] {
        var failures: [String] = []
        let model = Model(windowCount: 3)
        let controller = WorkspaceController(name: "Hidden tab minimum \(UUID())", access: access(for: model))
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        guard let chrome = controller.window.contentView as? WorkspaceChromeView else {
            return ["hidden-tab minimum fixture could not find its chrome"]
        }
        controller.window.setFrame(NSRect(x: 200, y: 200, width: 900, height: 600), display: true)
        controller.window.orderFrontRegardless()
        controller.session.onMessage = { model.notices.append($0) }
        let session = controller.session
        session.add(model.windows.map {
            WindowCandidate(element: $0.element, application: .current, title: "Hidden minimum probe")
        })
        session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        chrome.layoutSubtreeIfNeeded()
        let ids = session.windows.map(\.id)
        guard let hidden = ids.first(where: { session.cellIndex(for: $0) == nil }), let shown = session.cells[1],
              let hiddenIndex = ids.firstIndex(of: hidden), let shownIndex = ids.firstIndex(of: shown)
        else { return ["hidden-tab minimum fixture did not leave a tab hidden"] }
        // Behind the right pane, its minimum width would stick out of the workspace.
        session.activateCell(1)
        session.select(hidden)
        session.select(shown)
        guard session.cells[1] == shown, session.cellIndex(for: hidden) == nil else {
            return ["hidden-tab minimum fixture could not hide a tab behind the right pane"]
        }
        let paneWidth = chrome.gridAreas[1].frame.width
        let minimumWidth = paneWidth + 160
        model.windows[hiddenIndex].minimumSize.width = minimumWidth
        model.windows[hiddenIndex].frame.size.width = minimumWidth
        model.notices.removeAll()
        session.realign()
        chrome.layoutSubtreeIfNeeded()
        if !session.isSplit || chrome.gridAreas[1].frame.width > paneWidth + 0.5 {
            failures.append(
                "a hidden tab's minimum width widened the pane in front of it: "
                    + "\(paneWidth) → \(chrome.gridAreas[1].frame.width)"
            )
        }
        if model.notices.contains(where: \.needsAttention) {
            failures.append("a hidden tab that can't shrink to its pane warned: \(model.notices.map(\.text))")
        }
        let area = session.cells.compactMap { $0.flatMap { ids.firstIndex(of: $0) } }
            .reduce(CGRect.null) { $0.union(model.windows[$1].frame) }
        let hiddenFrame = model.windows[hiddenIndex].frame
        if !area.insetBy(dx: -0.5, dy: -0.5).contains(hiddenFrame) {
            failures.append("a hidden tab wider than its pane stuck out of the panes: \(hiddenFrame) outside \(area)")
        }

        guard chrome.stage.resizePaneBoundary(at: 1, edge: .left, by: 120) else {
            return failures + ["hidden-tab minimum fixture could not move the divider"]
        }
        chrome.layoutSubtreeIfNeeded()
        controller.syncIfVisible()
        let narrowed = chrome.gridAreas[1].frame.width
        if narrowed > paneWidth - 100 || model.windows[shownIndex].frame.width > narrowed + 0.5 {
            failures.append(
                "a hidden tab's minimum width kept the shown tab's pane from narrowing: \(paneWidth) → \(narrowed), "
                    + "shown window \(model.windows[shownIndex].frame.width)"
            )
        }

        session.select(hidden)
        chrome.layoutSubtreeIfNeeded()
        if session.cells[1] != hidden || chrome.gridAreas[1].frame.width < minimumWidth - 0.5
            || model.windows[hiddenIndex].frame.width < minimumWidth - 0.5
            || model.notices.contains(where: \.needsAttention)
        {
            failures.append(
                "showing the constrained tab did not fit its pane to it: pane \(chrome.gridAreas[1].frame.width), "
                    + "window \(model.windows[hiddenIndex].frame), notices \(model.notices.map(\.text))"
            )
        }
        session.select(shown)
        chrome.layoutSubtreeIfNeeded()
        if abs(chrome.gridAreas[1].frame.width - narrowed) > 0.5 {
            failures.append(
                "hiding the constrained tab again did not give back the narrowed pane: "
                    + "\(narrowed) → \(chrome.gridAreas[1].frame.width)"
            )
        }
        return failures
    }

    /// A split that is undone because a window doesn't fit its pane must not keep pane pins: a pinned single pane
    /// leaves no pane to switch tabs into, and every hidden tab then looked like the switch target.
    static func runConstraintCollapseChecks() -> [String] {
        var failures: [String] = []
        let model = Model(windowCount: 3)
        let controller = WorkspaceController(name: "Constraint collapse \(UUID())", access: access(for: model))
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        guard let chrome = controller.window.contentView as? WorkspaceChromeView else {
            return ["constraint-collapse fixture could not find its chrome"]
        }
        controller.window.setFrame(NSRect(x: 200, y: 200, width: 900, height: 600), display: true)
        controller.window.orderFrontRegardless()
        controller.session.add(model.windows.map {
            WindowCandidate(element: $0.element, application: .current, title: "Collapse probe")
        })
        let session = controller.session
        let ids = session.windows.map(\.id)
        func highlightedTabs() -> [NSView] {
            chrome.layoutSubtreeIfNeeded()
            return chrome.tabs.arrangedSubviews.filter { $0.layer?.borderWidth == 2 }
        }

        session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        session.setPanePinned(true, at: 0)
        session.setPanePinned(true, at: 1)
        if !highlightedTabs().isEmpty {
            failures.append("hidden tabs looked like the switch target while every pane was pinned")
        }
        session.setPanePinned(false, at: 1)
        guard let wide = session.cells[1].flatMap({ id in ids.firstIndex(of: id) }) else {
            return failures + ["constraint-collapse fixture did not show a second pane"]
        }
        model.windows[wide].minimumSize.width = controller.window.frame.width + 200
        model.windows[wide].frame.size.width = model.windows[wide].minimumSize.width
        session.realign()
        if session.isSplit {
            return failures + ["a window wider than the workspace did not undo the split"]
        }
        if !session.pinnedCells.isEmpty || session.tabSwitchCell != 0 {
            failures.append(
                "undoing the split kept pane pins: pinned \(session.pinnedCells), "
                    + "switch cell \(String(describing: session.tabSwitchCell))"
            )
        }
        if highlightedTabs().count != 1 {
            failures.append("undoing the split highlighted \(highlightedTabs().count) tabs as the switch target")
        }
        guard let hidden = ids.first(where: { session.cellIndex(for: $0) == nil }) else {
            return failures + ["constraint-collapse fixture had no hidden tab"]
        }
        session.select(hidden)
        if session.selectedID != hidden {
            failures.append("selecting a tab after the split was undone did not show it")
        }

        let (removal, _) = fixture(registering: [0, 1])
        removal.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        removal.setPanePinned(true, at: 0)
        if let other = removal.cells[1], removal.remove(other),
           !removal.pinnedCells.isEmpty || removal.tabSwitchCell != 0
        {
            failures.append("removing down to one tab kept its pane pinned")
        }
        return failures
    }

    static func runEnhancedUIFrameChecks() -> [String] {
        let helper: ActivationHelperProcess
        switch ActivationHelperProcess.launch(resizable: true) {
        case .success(let launched): helper = launched
        case .failure(let failure): return [failure.message]
        }
        defer { helper.terminate() }

        let application = AXUIElementCreateApplication(helper.pid)
        AXUIElementSetMessagingTimeout(application, 0.3)
        let attribute = "AXEnhancedUserInterface"
        let wasEnhanced = (try? WindowAccess.value(application, attribute) as? Bool) ?? false
        defer {
            _ = AXUIElementSetAttributeValue(
                application, attribute as CFString, wasEnhanced ? kCFBooleanTrue : kCFBooleanFalse
            )
        }
        _ = AXUIElementSetAttributeValue(application, attribute as CFString, kCFBooleanTrue)
        guard (try? WindowAccess.value(application, attribute) as? Bool) == true else {
            return ["could not enable Enhanced UI on the helper application"]
        }

        guard let process = NSRunningApplication(processIdentifier: helper.pid),
              let windows = WindowAccess.windowElements(process),
              let window = windows.first(where: { WindowAccess.windowID(of: $0) == CGWindowID(helper.windows[0]) }),
              let before = try? WindowAccess.frame(window)
        else {
            return ["could not find the Enhanced UI helper window"]
        }
        let target = CGRect(
            x: before.minX, y: before.minY + 24, width: before.width, height: before.height - 24
        )
        do {
            try WindowAccess.setFrame(window, target)
        } catch {
            return ["could not resize the Enhanced UI helper window: \(error.localizedDescription)"]
        }

        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        guard let actual = try? WindowAccess.frame(window),
              WindowGeometry.fits(actual, requested: target, tolerance: 1)
        else {
            return [
                "Enhanced UI frame change did not reach its target "
                    + "(actual: \(String(describing: try? WindowAccess.frame(window))), target: \(target))"
            ]
        }
        guard (try? WindowAccess.value(application, attribute) as? Bool) == true else {
            return ["Enhanced UI was not restored after changing the helper window frame"]
        }
        return []
    }

    static func runManyTabMoveChecks() -> [String] {
        var failures: [String] = []
        let (session, model) = fixture(registering: Array(0 ..< 20), windowCount: 20)
        var clearedDuringMove = false
        session.onPresentedFrames = { model.paneFrames = $0 }
        let selectedID = session.selectedID!
        model.paneFrames = [selectedID: model.target]
        model.target.origin.x += 80
        session.targetFrames = { [0: model.target] }
        model.onMove = {
            if model.paneFrames.isEmpty { clearedDuringMove = true }
        }
        session.sync()
        if clearedDuringMove || model.paneFrames[selectedID] != model.target {
            failures.append("many-tab move blanked the entire pane or did not restore the selected window")
        }
        return failures
    }

    @MainActor private final class NewWindowTarget: NSObject {
        @objc func newWindow(_ sender: Any?) {
            let window = NSWindow(contentRect: NSRect(x: 240, y: 220, width: 360, height: 240),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = "New helper window"
            window.orderFront(nil)
        }
    }

    static func runNewWindowLaunchCheck() async -> [String] {
        let helper: ActivationHelperProcess
        switch ActivationHelperProcess.launch(resizable: true) {
        case .success(let launched): helper = launched
        case .failure(let failure): return [failure.message]
        }
        defer { helper.terminate() }
        guard let app = NSRunningApplication(processIdentifier: helper.pid),
              let existing = WindowAccess.applicationWindows(app), existing.count == 3
        else { return ["couldn't list the helper's three existing windows"] }
        var client = WindowAccessClient()
        var onRequest: @MainActor () -> Void = {}
        client.requestNewWindow = { app in
            await onRequest()
            try await WindowAccess.requestNewWindow(app)
        }
        let session = WindowSession(access: client)
        let old = existing[0].element
        guard let oldFrame = try? WindowAccess.frame(old) else { return ["could not read the helper frame"] }
        session.targetFrame = { oldFrame }
        session.add(existing[0])
        guard let oldTab = session.selectedID else { return ["could not register the helper's old window"] }
        session.newTab()
        guard let page = session.selectedID else { return ["no start page"] }
        onRequest = { [weak session] in session?.observeFocusedWindow(old) }
        do {
            let windows = try await session.launchCandidates(for: app, from: page, alreadyRunning: true)
            guard windows.count == 1, windows[0].title == "New helper window",
                  let number = WindowAccess.windowID(of: windows[0].element), !helper.windows.contains(Int(number)),
                  WindowAccess.applicationWindows(app)?.count == existing.count + 1, session.selectedID == page
            else { return ["launch returned \(windows.count) candidates instead of creating one new window"] }
            session.observeFocusedWindow(old)
            guard session.selectedID == oldTab else { return ["old window focus still suppressed after launch"] }
            return []
        } catch { return ["new window in running app: \(error.localizedDescription)"] }
    }

    /// Reads Finder's real Dock menu, and chooses its new-window item through a start page. The Dock briefly shows
    /// the menu, and the Finder window that opens is closed again.
    static func runDockMenuCheck() async -> [String] {
        guard WindowAccess.isTrusted,
              let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first,
              let url = finder.bundleURL
        else { return ["the Dock menu check needs Accessibility permission and a running Finder"] }
        if !WindowAccess.hasDockItem(for: url) { return ["Finder had no Dock item"] }
        if WindowAccess.hasDockItem(for: URL(fileURLWithPath: "/Fixture.app")) {
            return ["a missing app had a Dock item"]
        }
        if WindowAccess.runningApplication(at: url)?.processIdentifier != finder.processIdentifier {
            return ["Finder's URL didn't resolve to the running Finder"]
        }
        func children(_ element: AXUIElement) -> [AXUIElement] {
            (try? WindowAccess.value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
        }
        func dockShowsMenu() -> Bool {
            guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
            else { return false }
            return children(AXUIElementCreateApplication(dock.processIdentifier)).flatMap(children).flatMap(children)
                .contains { (try? WindowAccess.value($0, kAXRoleAttribute) as? String) == kAXMenuRole }
        }
        let items: [DockMenuItem]
        do {
            guard let read = try WindowAccess.dockMenu(for: url), !read.isEmpty else {
                return ["Finder's Dock menu was missing or empty"]
            }
            items = read
        } catch { return ["couldn't read Finder's Dock menu: \(error.localizedDescription)"] }
        var failures: [String] = []
        if dockShowsMenu() { failures.append("the Dock menu stayed open after it was read") }
        if !items.contains(where: { !$0.submenu.isEmpty }) {
            failures.append("Finder's Dock menu had no Options submenu: \(items.map(\.title))")
        }
        guard let index = items.indices.first(where: {
            items[$0].performsAction && items[$0].isEnabled && !items[$0].isChecked
                && items[$0].title.contains("Finder")
        }), let path = DockMenuPath(indices: [index], in: items), !items.isDockCommand(path)
        else { return failures + ["Finder's Dock menu had no item that opens a window: \(items.map(\.title))"] }
        let session = WindowSession(access: WindowAccessClient())
        session.newTab()
        guard let page = session.selectedID else { return failures + ["no start page"] }
        do {
            let windows = try await session.chooseDockMenuItem(path, in: items, of: url, from: page)
            for window in windows { try? WindowAccess.close(window.element) }
            if windows.count != 1 || windows.first?.application.processIdentifier != finder.processIdentifier {
                failures.append("choosing \(path) returned \(windows.map(\.label)) instead of a new Finder window")
            }
        } catch { failures.append("choosing from Finder's Dock menu: \(error.localizedDescription)") }
        if dockShowsMenu() { failures.append("the Dock menu stayed open after an item was chosen") }
        return failures
    }

    /// Child process for `runFrontWindowOnlyActivationChecks`: an inactive app with three windows. With `clientDrag`,
    /// pressing a window's content drags the window through `performDrag(with:)`, like Chrome's and Electron's title bars.
    static func runActivationHelper(_ application: NSApplication, resizable: Bool = false, clientDrag: Bool = false) {
        // Regular apps activate themselves at launch; becoming regular afterwards keeps this one in the background.
        application.setActivationPolicy(.accessory)
        DispatchQueue.main.async { application.setActivationPolicy(.regular) }
        let target = NewWindowTarget()
        let menu = NSMenu()
        menu.addItem(withTitle: "Smoke", action: nil, keyEquivalent: "").submenu = NSMenu(title: "Smoke")
        let file = NSMenu(title: "File")
        menu.addItem(withTitle: "File", action: nil, keyEquivalent: "").submenu = file
        let create = file.addItem(
            withTitle: "New Window",
            action: #selector(NewWindowTarget.newWindow(_:)),
            keyEquivalent: "n"
        )
        create.target = target
        application.mainMenu = menu
        let windows = (0 ..< 3).map { index in
            let window = NSWindow(
                contentRect: NSRect(x: 300 + index * 40, y: 300 + index * 40, width: 300, height: 200),
                styleMask: resizable ? [.titled, .resizable, .miniaturizable] : [.titled], backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            if resizable { window.collectionBehavior.insert(.fullScreenPrimary) }
            if clientDrag { window.contentView = ClientDragView() }
            window.orderFrontRegardless()
            return window
        }
        print(
            ([ProcessInfo.processInfo.processIdentifier] + windows.map { Int32($0.windowNumber) })
                .map(String.init).joined(separator: " ")
        )
        fflush(stdout)
        DispatchQueue.global().async {
            defer { withExtendedLifetime(target) {} }
            while let line = readLine() {
                if line.hasPrefix("raise "), let index = Int(line.dropFirst(6)) {
                    DispatchQueue.main.async { windows[index].orderFrontRegardless() }
                } else if line.hasPrefix("zoom "), let index = Int(line.dropFirst(5)) {
                    DispatchQueue.main.async { windows[index].zoom(nil) }
                } else if line.hasPrefix("minimize "), let index = Int(line.dropFirst(9)) {
                    DispatchQueue.main.async { windows[index].miniaturize(nil) }
                } else if line.hasPrefix("fullscreen "), let index = Int(line.dropFirst(11)) {
                    DispatchQueue.main.async { windows[index].toggleFullScreen(nil) }
                } else if line.hasPrefix("space "), case let fields = line.split(separator: " "), fields.count == 3,
                          let index = Int(fields[1]), let space = UInt64(fields[2]) {
                    DispatchQueue.main.async { SpaceTransferSmoke.move(windows[index], toSpace: space) }
                } else if line.hasPrefix("yield "), let pid = pid_t(line.dropFirst(6)) {
                    // Stands in for the Dock, which lets the app whose Dock menu item was chosen activate itself.
                    DispatchQueue.main.async {
                        if #available(macOS 14, *), let target = NSRunningApplication(processIdentifier: pid) {
                            application.yieldActivation(to: target)
                        }
                    }
                } else if line.hasPrefix("activate "), let pid = pid_t(line.dropFirst(9)) {
                    // Like the Dock, activates the app with all of its windows.
                    DispatchQueue.main.async {
                        if #available(macOS 14, *), let target = NSRunningApplication(processIdentifier: pid) {
                            _ = target.activate(from: .current, options: [.activateAllWindows])
                        }
                    }
                }
            }
            exit(0)
        }
    }

    private final class ClientDragView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }

    /// A running `runActivationHelper` process, which can take activation away from the harness.
    final class ActivationHelperProcess {
        let pid: pid_t
        let windows: [Int]
        private let process: Process
        private let input: Pipe

        /// Fails with a description when the helper cannot be launched.
        static func launch(
            resizable: Bool = false, clientDrag: Bool = false
        ) -> Result<ActivationHelperProcess, SmokeFailure> {
            guard let executable = Bundle.main.executableURL else {
                return .failure(.init("activation helper could not find its executable"))
            }
            let process = Process()
            let output = Pipe()
            let input = Pipe()
            process.executableURL = executable
            process.arguments = [
                clientDrag ? "--client-drag-helper" : resizable ? "--resizable-helper" : "--activation-helper"
            ]
            process.standardOutput = output
            process.standardInput = input
            do { try process.run() } catch {
                return .failure(.init("activation helper failed to launch: \(error.localizedDescription)"))
            }
            let fields = (String(data: output.fileHandleForReading.availableData, encoding: .utf8) ?? "")
                .split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
            guard fields.count == 4 else {
                process.terminate()
                process.waitUntilExit()
                return .failure(.init("activation helper did not report its windows"))
            }
            return .success(
                ActivationHelperProcess(
                    process: process, input: input, pid: pid_t(fields[0]), windows: Array(fields[1...])
                )
            )
        }

        private init(process: Process, input: Pipe, pid: pid_t, windows: [Int]) {
            self.process = process
            self.input = input
            self.pid = pid
            self.windows = windows
        }

        func send(_ command: String) { input.fileHandleForWriting.write(Data("\(command)\n".utf8)) }

        func terminate() {
            process.terminate()
            process.waitUntilExit()
        }
    }

    struct SmokeFailure: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    /// Uses real windows of another process and changes the active application, so it runs in its own
    /// harness process (`--activation-only`) that is not the active app when it launches the helper.
    static func runFrontWindowOnlyActivationChecks() -> [String] {
        let helper: ActivationHelperProcess
        switch ActivationHelperProcess.launch() {
        case .success(let launched): helper = launched
        case .failure(let failure): return [failure.message]
        }
        defer { helper.terminate() }
        let helperPID = helper.pid
        let helperWindows = helper.windows
        func wait(_ seconds: TimeInterval, until condition: () -> Bool = { false }) {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        }
        func stackIndex(_ number: Int) -> Int {
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            return list.firstIndex { $0[kCGWindowNumber as String] as? Int == number } ?? Int.max
        }
        wait(0.5)
        let otherApplication = NSWindow(
            contentRect: NSRect(x: 250, y: 250, width: 500, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        otherApplication.isReleasedWhenClosed = false
        otherApplication.orderFrontRegardless()
        defer { otherApplication.close() }
        let other = otherApplication.windowNumber
        wait(0.3)
        // The registered window is raised within its inactive app before the app is activated.
        helper.send("raise 2")
        wait(2) { stackIndex(helperWindows[2]) < stackIndex(other) }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == helperPID
            || helperWindows[..<2].contains(where: { stackIndex($0) < stackIndex(other) })
        {
            return [
                "activation fixture did not start with unregistered windows behind another app "
                    + "(helper frontmost: \(NSWorkspace.shared.frontmostApplication?.processIdentifier == helperPID), "
                    + "stack: \(helperWindows.map(stackIndex)) vs \(stackIndex(other)))"
            ]
        }
        guard WindowAccess.activateFrontWindowOnly(helperPID) else {
            return ["front-window-only app activation is unavailable, so tab focus would raise every app window"]
        }
        wait(2) { NSWorkspace.shared.frontmostApplication?.processIdentifier == helperPID }
        wait(0.4)
        var failures: [String] = []
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != helperPID {
            failures.append("front-window-only activation did not make the window's app frontmost")
        }
        if stackIndex(helperWindows[2]) > stackIndex(other) {
            failures.append("front-window-only activation did not keep the registered window in front")
        }
        if helperWindows[..<2].contains(where: { stackIndex($0) < stackIndex(other) }) {
            failures.append("activating a tab's app brought its unregistered windows above other apps")
        }
        return failures
    }

    /// An app that stops answering, e.g. while the Mac is short of memory, must not keep stalling the main thread: the
    /// periodic checks, clicks and drags wait for it once at most, and it is followed again once it answers.
    static func runUnresponsiveApplicationChecks() -> [String] {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            return ["the unresponsive app fixture needs the Dock as a second application"]
        }
        final class Hang: @unchecked Sendable {
            private let lock = NSLock()
            private var hanging = false
            private var stalls = 0
            var isHanging: Bool {
                get { lock.withLock { hanging } }
                set { lock.withLock { hanging = newValue } }
            }
            /// Requests that kept the main thread waiting.
            var mainThreadStalls: Int { lock.withLock { stalls } }
            /// Waits like an Accessibility request that times out, and returns whether it did.
            func timesOut(_ index: Int?) -> Bool {
                guard let index, index > 0, isHanging else { return false }
                if Thread.isMainThread { lock.withLock { stalls += 1 } }
                Thread.sleep(forTimeInterval: 0.25)
                return true
            }
        }
        let hang = Hang()
        let model = Model(windowCount: 4)
        var client = access(for: model)
        let answering = client
        client.windowID = { hang.timesOut(try? model.index(of: $0)) ? nil : answering.windowID($0) }
        client.probe = {
            hang.timesOut(try? model.index(of: $0))
                ? WindowProbeResult(error: .cannotComplete, title: nil) : answering.probe($0)
        }
        client.isFullScreen = { hang.timesOut(try? model.index(of: $0)) ? false : answering.isFullScreen($0) }
        client.frame = {
            if hang.timesOut(try? model.index(of: $0)) {
                throw WindowAccessError(operation: kAXPositionAttribute, code: .cannotComplete)
            }
            return try answering.frame($0)
        }
        let controller = WorkspaceController(name: "Unresponsive app", access: client)
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        controller.managedWindowMoveAction = .follow
        controller.window.orderFrontRegardless()
        // The first window's app keeps answering; the others belong to the app that stops.
        controller.session.add(model.windows.enumerated().map { index, window in
            WindowCandidate(element: window.element, application: index == 0 ? dock : .current, title: "Test \(index)")
        })
        controller.session.select(controller.session.windows[0].id)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        controller.refreshWindowSpaces()
        controller.session.pruneClosedWindows()

        var failures: [String] = []
        func title(_ index: Int) -> String? {
            controller.session.windows.first { CFEqual($0.candidate.element, model.windows[index].element) }?
                .candidate.title
        }
        hang.isHanging = true
        for _ in 0 ..< 3 {
            controller.refreshWindowSpaces()
            controller.session.pruneClosedWindows()
        }
        if hang.mainThreadStalls > 1 {
            failures.append("periodic checks waited \(hang.mainThreadStalls) times for an app that doesn't answer")
        }
        let stallsBeforePress = hang.mainThreadStalls
        var press = ManagedWindowPress()
        press.windowReceivingClick = { _, _ in 1 }
        press.windows = {
            [WindowServerWindow(id: 1, processID: dock.processIdentifier, frame: model.windows[0].frame)]
        }
        press.begin(at: .zero, reachedWindowDock: false, controllers: [controller])
        if !controller.isTrackingManagedWindowDrag {
            failures.append("a window could not be dragged while another tab's app doesn't answer")
        }
        controller.cancelManagedWindowDrag()
        if hang.mainThreadStalls > stallsBeforePress {
            failures.append(
                "a press waited \(hang.mainThreadStalls - stallsBeforePress) times for an app that doesn't answer"
            )
        }
        model.titles[0] = "Still followed"
        controller.session.pruneClosedWindows()
        if title(0) != "Still followed" {
            failures.append("an app that doesn't answer stopped other apps' tabs from being updated")
        }
        if controller.session.windows.count != 4 { failures.append("an app that doesn't answer lost its tabs") }

        hang.isHanging = false
        model.titles[1] = "Answers again"
        let deadline = Date().addingTimeInterval(6)
        while title(1) != "Answers again", Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            controller.session.pruneClosedWindows()
        }
        if title(1) != "Answers again" {
            failures.append("an app that answers again was not followed again")
        }
        return failures
    }

    /// A tab whose window stops answering must not take over another workspace's window of the same app,
    /// which would leave both workspaces managing it and make it impossible to move.
    static func runReresolveChecks() -> [String] {
        var failures: [String] = []
        let (renamed, renameModel) = fixture(registering: [0], windowCount: 1)
        renameModel.titles[0] = "Updated title"
        renamed.pruneClosedWindows()
        if renamed.windows[0].candidate.title != "Updated title" || renameModel.changeCount != 1 {
            failures.append("a changed window title was not reflected in the session")
        }
        renamed.pruneClosedWindows()
        if renameModel.changeCount != 1 {
            failures.append("an unchanged window title triggered another session update")
        }
        renameModel.titles[0] = ""
        renamed.pruneClosedWindows()
        if !renamed.windows[0].candidate.title.isEmpty || renameModel.changeCount != 2 {
            failures.append("a removed window title was not reflected in the session")
        }

        let model = Model(windowCount: 3)
        let (first, _) = fixture(registering: [0], sharedModel: model)
        let (second, _) = fixture(registering: [1], sharedModel: model)
        first.isClaimedElsewhere = { second.contains($0) }
        second.isClaimedElsewhere = { first.contains($0) }
        func manages(_ session: WindowSession, _ index: Int) -> Bool {
            session.windows.contains { CFEqual($0.candidate.element, model.windows[index].element) }
        }

        // A busy app (e.g. VS Code timing out) still owns the window.
        model.listedWindows = [1, 2]
        model.probeErrors = [0: .cannotComplete]
        first.pruneClosedWindows()
        first.pruneClosedWindows()
        if !manages(first, 0) || first.windows.count != 1 {
            failures.append("a tab whose window was busy was re-bound or dropped")
        }

        // The window closed while the app's only other window belongs to another workspace.
        model.listedWindows = [1]
        model.probeErrors = [0: .invalidUIElement]
        first.pruneClosedWindows()
        if manages(first, 1) {
            failures.append("a tab whose window closed took over another workspace's window")
        }
        first.pruneClosedWindows()
        if !first.windows.isEmpty {
            failures.append("a tab whose window closed was not removed")
        }
        if !second.transferWindow(second.windows[0].id, to: first) || !manages(first, 1) || !second.windows.isEmpty {
            failures.append("a window could not be moved to a workspace whose closed tab had the same app")
        }

        // A stale element of a window that still exists is found again among unclaimed windows.
        let (third, _) = fixture(registering: [0], sharedModel: model)
        third.isClaimedElsewhere = { first.contains($0) }
        model.listedWindows = [1, 2]
        third.pruneClosedWindows()
        if !manages(third, 2) || third.windows.count != 1 {
            failures.append("a tab with a stale element was not re-resolved to its app's unclaimed window")
        }
        return failures
    }

    static func runOutsideTabDropChecks() -> [String] {
        var failures: [String] = []
        let suite = "WindowDockOutsideDropSmoke-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return ["could not create isolated settings"] }
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = TabOutsideDropSettings(defaults: defaults)
        if settings.action != .release { failures.append("outside drop did not default to release") }
        let menu = settings.menu()
        if menu.items.count != 4 || menu.items.map(\.state) != [.on, .off, .off, .off] {
            failures.append("outside drop settings menu did not show four options with release selected")
        }
        for (index, action) in TabOutsideDropAction.allCases.enumerated() where menu.items.indices.contains(index) {
            let item = menu.items[index]
            if let selector = item.action { NSApp.sendAction(selector, to: item.target, from: item) }
            if TabOutsideDropSettings(defaults: defaults).action != action
                || settings.menu().items[index].state != .on
            {
                failures.append("outside drop setting did not persist or show selection: \(action)")
            }
        }

        let model = Model(windowCount: 1)
        let source = WorkspaceController(name: "Outside source", access: access(for: model))
        var created: [WorkspaceController] = []
        defer {
            for controller in [source] + created {
                controller.hideTabTransferTargets()
                controller.quitting = true
                controller.window.orderOut(nil)
            }
        }
        guard let chrome = source.window.contentView as? WorkspaceChromeView else {
            return failures + ["outside drop fixture has no chrome"]
        }
        source.window.orderFrontRegardless()
        let candidate = WindowCandidate(element: model.windows[0].element, application: .current, title: "Outside")
        source.session.add(candidate)
        let originalID = source.session.windows[0].id
        let transfer = WorkspaceTabTransfer { [source] + created }
        var action: TabOutsideDropAction = .nothing
        var releases = 0
        var transfers = 0
        var creationPoint: NSPoint?
        var duplicateOnCreate = false
        var discards = 0
        transfer.outsideDropAction = { action }
        transfer.onRelease = { _ in releases += 1 }
        transfer.onTransfer = { _, _ in transfers += 1 }
        transfer.createWorkspace = { point in
            creationPoint = point
            let controller = WorkspaceController(name: "Created", access: access(for: model))
            created.append(controller)
            transfer.attach(controller)
            controller.window.orderFrontRegardless()
            if duplicateOnCreate { controller.session.add(candidate) }
            return controller
        }
        transfer.discardWorkspace = { controller in
            discards += 1
            controller.window.orderOut(nil)
        }
        transfer.attach(source)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let outside = NSPoint(x: source.window.frame.maxX + 500, y: source.window.frame.maxY + 500)
        func drag(to point: NSPoint? = nil, cancelled: Bool = false) {
            chrome.layoutSubtreeIfNeeded()
            guard let button = (chrome.tabs.arrangedSubviews.first as? WorkspaceTabGroup)?.arrangedSubviews.first
                as? WorkspaceTabButton else {
                failures.append("outside drop fixture could not find a tab")
                return
            }
            let token = UUID().uuidString
            board.clearContents()
            board.setString(token, forType: workspaceTabDragType)
            button.onDragBegin?(button, token, NSPoint(x: 10, y: 10), NSImage(size: NSSize(width: 100, height: 28)))
            button.onDragMove?(board, point ?? outside)
            button.onDragEnd?(board, point ?? outside, cancelled)
        }
        drag()
        if source.session.windows.map(\.id) != [originalID] || !created.isEmpty || releases != 0 {
            failures.append("do-nothing outside drop changed the workspace")
        }
        action = .newWorkspace
        drag(cancelled: true)
        if source.session.windows.map(\.id) != [originalID] || !created.isEmpty {
            failures.append("cancelled outside drop created a workspace or moved the tab")
        }
        drag()
        if created.count != 1 || creationPoint != outside || transfers != 1 || !source.session.windows.isEmpty
            || created.first?.session.windows.first?.id != originalID
            || created.first?.session.windows.first?.originalFrame != model.windows[0].originalFrame
        {
            failures.append("outside drop did not transfer the tab to a new workspace with its original state")
        }
        if let destination = created.first {
            _ = destination.session.transferWindow(originalID, to: source.session)
            destination.window.orderOut(nil)
        }
        duplicateOnCreate = true
        drag()
        if discards != 1 || transfers != 1 || source.session.windows.map(\.id) != [originalID] {
            failures.append("a failed new-workspace transfer did not retain the source tab and discard the workspace")
        }
        action = .release
        drag()
        if !source.session.windows.isEmpty || releases != 1 || model.windows[0].frame != model.windows[0].originalFrame
            || !model.closeRequests.isEmpty
        {
            failures.append("outside release did not restore and release the window")
        }
        // Releasing only releases, even when the tab's × button closes windows.
        source.session.add(candidate)
        source.session.closesWindowsOnRelease = true
        drag()
        if !source.session.windows.isEmpty || releases != 2 || model.windows[0].frame != model.windows[0].originalFrame
            || !model.closeRequests.isEmpty
        {
            failures.append("outside release closed the window because of the close-on-release setting")
        }
        source.session.add(candidate)
        source.removeSelected()
        if !source.session.windows.isEmpty || !model.closeRequests.isEmpty {
            failures.append("releasing the selected tab closed its window because of the close-on-release setting")
        }
        source.session.closesWindowsOnRelease = false
        source.session.add(candidate)
        model.onClose = { _ in throw InjectedFailure() }
        let closeID = source.session.windows[0].id
        source.closeSelectedWindow()
        if model.closeRequests != [0] || source.session.windows.map(\.id) != [closeID] {
            failures.append("closing the selected tab's window did not ask it to close or removed a tab still open")
        }
        action = .close
        drag()
        if model.closeRequests != [0, 0] || source.session.windows.map(\.id) != [closeID] || releases != 2 {
            failures.append("outside close did not ask the window to close or removed a tab whose close failed")
        }
        duplicateOnCreate = false
        let panePoint = NSPoint(x: source.window.frame.midX, y: source.window.frame.midY)
        action = .nothing
        drag(to: panePoint)
        if source.session.windows.map(\.id) != [closeID] || created.count != 2 {
            failures.append("do-nothing over the only pane changed the workspace")
        }
        action = .newWorkspace
        drag(to: panePoint, cancelled: true)
        if source.session.windows.map(\.id) != [closeID] || created.count != 2 {
            failures.append("cancelling over the only pane changed the workspace")
        }
        drag(to: panePoint)
        if created.count != 3 || creationPoint != panePoint || transfers != 2
            || !source.session.windows.isEmpty || created.last?.session.windows.first?.id != closeID
        {
            failures.append("dropping a tab over the only pane did not create a workspace")
        }
        if let destination = created.last, destination.session.windows.contains(where: { $0.id == closeID }) {
            _ = destination.session.transferWindow(closeID, to: source.session)
            destination.window.orderOut(nil)
        }
        source.window.orderFrontRegardless()
        source.session.setSplit(true)
        chrome.layoutSubtreeIfNeeded()
        if chrome.gridAreas.count == 2 {
            let pane = chrome.gridAreas[1]
            let splitPoint = source.window.convertPoint(
                toScreen: pane.convert(NSPoint(x: pane.bounds.midX, y: pane.bounds.midY), to: nil)
            )
            action = .release
            drag(to: splitPoint)
            if source.session.cells[1] != closeID || releases != 2 {
                failures.append("dropping in a split pane did not move the tab within the workspace")
            }
        } else {
            failures.append("could not create split pane fixture")
        }
        source.session.setSplit(false)
        drag(to: panePoint)
        if !source.session.windows.isEmpty || releases != 3 {
            failures.append("dropping over the only pane did not release the tab")
        }
        source.session.add(candidate)
        action = .close
        model.onClose = { model.probeErrors[$0] = .invalidUIElement }
        drag()
        if !source.session.windows.isEmpty || model.closeRequests != [0, 0, 0] || releases != 4 {
            failures.append("outside close did not close the window and remove its tab")
        }
        return failures
    }

    /// The tab menu sends a window tab to another workspace or a new one, as dropping it there would.
    static func runTabSendMenuChecks() -> [String] {
        let model = Model(windowCount: 3)
        let source = WorkspaceController(name: "Send source", access: access(for: model))
        let destination = WorkspaceController(name: "Send destination", access: access(for: model))
        let hidden = WorkspaceController(name: "Send hidden", access: access(for: model))
        var created: [WorkspaceController] = []
        defer {
            for controller in [source, destination, hidden] + created {
                controller.hideTabTransferTargets()
                controller.quitting = true
                controller.window.orderOut(nil)
            }
        }
        let transfer = WorkspaceTabTransfer { [source, destination, hidden] + created }
        var transfers: [(WorkspaceController, WorkspaceController)] = []
        transfer.onTransfer = { transfers.append(($0, $1)) }
        transfer.createWorkspace = { _ in
            let controller = WorkspaceController(name: "Send created", access: access(for: model))
            created.append(controller)
            transfer.attach(controller)
            controller.window.orderFrontRegardless()
            return controller
        }
        [source, destination, hidden].forEach(transfer.attach)
        source.session.add(WindowCandidate(element: model.windows[0].element, application: .current, title: "Sent"))
        source.session.add(WindowCandidate(element: model.windows[1].element, application: .current, title: "Stays"))
        destination.session.add(
            WindowCandidate(element: model.windows[2].element, application: .current, title: "Destination")
        )
        destination.window.orderFrontRegardless()
        source.window.orderFrontRegardless()

        func sendMenu(_ tab: Int) -> NSMenu? {
            guard let chrome = source.window.contentView as? WorkspaceChromeView,
                  let event = NSEvent.mouseEvent(
                      with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                      windowNumber: source.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                      pressure: 1
                  )
            else { return nil }
            chrome.layoutSubtreeIfNeeded()
            let menu = chrome.tabs.arrangedSubviews.compactMap {
                ($0 as? WorkspaceTabGroup)?.arrangedSubviews.first as? NSButton
            }.first { $0.tag == tab }?.menu(for: event)?.item(withTitle: L("別のワークスペースへ移動"))?.submenu
            menu?.update()
            return menu
        }
        func perform(_ item: NSMenuItem?) {
            guard let item, item.isEnabled, let action = item.action else { return }
            NSApp.sendAction(action, to: item.target, from: item)
        }
        func inFront(_ front: WorkspaceController, of back: WorkspaceController) -> Bool {
            let order = NSApp.orderedWindows
            guard let first = order.firstIndex(where: { $0 === front.window }),
                  let second = order.firstIndex(where: { $0 === back.window })
            else { return false }
            return first < second
        }

        var failures: [String] = []
        guard let menu = sendMenu(0) else { return ["the tab menu did not offer moving the tab to another workspace"] }
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        if titles != ["Send destination", "Send hidden", L("新規ワークスペース")] {
            failures.append("the move menu did not list the other workspaces and a new one: \(titles)")
        }
        if menu.item(withTitle: "Send hidden")?.isEnabled != false {
            failures.append("the move menu offered a workspace that cannot take a tab now")
        }
        let sentID = source.session.tabIDs[0]
        perform(menu.item(withTitle: "Send destination"))
        if source.session.tabIDs.contains(sentID) || destination.session.tabIDs.last != sentID
            || destination.session.selectedID != sentID || transfers.count != 1 || transfers.first?.0 !== source
            || transfers.first?.1 !== destination
        {
            failures.append("moving a tab from its menu did not transfer and select it in the destination")
        }
        if !inFront(destination, of: source) {
            failures.append("moving a tab from its menu did not bring the destination forward")
        }

        source.window.orderFrontRegardless()
        let staysID = source.session.tabIDs.first
        perform(sendMenu(0)?.item(withTitle: L("新規ワークスペース")))
        if created.count != 1 || created.first?.session.tabIDs != staysID.map({ [$0] }) || !source.session.tabIDs
            .isEmpty || transfers.count != 2
        {
            failures.append("moving a tab to a new workspace from its menu did not create one holding the tab")
        }

        source.session.newTab()
        if sendMenu(0) != nil {
            failures.append("a start page offered to move to another workspace")
        }
        return failures
    }

    static func runTabTransferRevealChecks() -> [String] {
        let model = Model(windowCount: 3)
        let source = WorkspaceController(name: "Reveal source", access: access(for: model))
        let destination = WorkspaceController(name: "Reveal destination", access: access(for: model))
        defer {
            for controller in [source, destination] {
                controller.hideTabTransferTargets()
                controller.quitting = true
                controller.window.orderOut(nil)
            }
        }
        guard let visible = NSScreen.main?.visibleFrame,
              let chrome = source.window.contentView as? WorkspaceChromeView,
              let destinationChrome = destination.window.contentView as? WorkspaceChromeView
        else {
            return ["tab reveal fixture could not find its screen or content"]
        }
        source.window.setFrame(
            NSRect(x: visible.minX + 40, y: visible.minY + 40, width: 700, height: 500), display: true
        )
        destination.window.setFrame(source.window.frame.offsetBy(dx: 400, dy: 100), display: true)
        source.session.add(WindowCandidate(element: model.windows[0].element, application: .current, title: "Moved"))
        source.session.add(WindowCandidate(element: model.windows[1].element, application: .current, title: "Stays"))
        destination.session.add(
            WindowCandidate(element: model.windows[2].element, application: .current, title: "Destination")
        )
        destination.window.orderFrontRegardless()
        source.window.orderFrontRegardless()
        chrome.layoutSubtreeIfNeeded()
        destinationChrome.layoutSubtreeIfNeeded()
        let sourceFrame = source.window.frame
        let destinationFrame = destination.window.frame
        let sourceOnly = NSPoint(x: sourceFrame.minX + 60, y: sourceFrame.minY + 60)
        let destinationOnly = NSPoint(x: destinationFrame.maxX - 60, y: destinationFrame.midY)
        let overlap = NSPoint(x: destinationFrame.minX + 60, y: destinationFrame.minY + 60)
        guard !destinationFrame.contains(sourceOnly), !sourceFrame.contains(destinationOnly),
              sourceFrame.contains(overlap), destinationFrame.contains(overlap), !source.tabRowContains(overlap)
        else {
            return ["tab reveal fixture could not place overlapping workspaces: \(sourceFrame) \(destinationFrame)"]
        }

        let transfer = WorkspaceTabTransfer { [source, destination] }
        var transfers: [(WorkspaceController, WorkspaceController)] = []
        transfer.onTransfer = { transfers.append(($0, $1)) }
        transfer.attach(source)
        transfer.attach(destination)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var button: WorkspaceTabButton?
        func begin() {
            chrome.layoutSubtreeIfNeeded()
            button =
                (chrome.tabs.arrangedSubviews.first as? WorkspaceTabGroup)?.arrangedSubviews.first
                    as? WorkspaceTabButton
            let token = UUID().uuidString
            board.clearContents()
            board.setString(token, forType: workspaceTabDragType)
            button?.onDragBegin?(button!, token, NSPoint(x: 10, y: 10), NSImage(size: NSSize(width: 100, height: 28)))
        }
        func move(_ point: NSPoint) { button?.onDragMove?(board, point) }
        func end(_ point: NSPoint, cancelled: Bool) { button?.onDragEnd?(board, point, cancelled) }
        func inFront(_ front: WorkspaceController, of back: WorkspaceController) -> Bool {
            let order = NSApp.orderedWindows
            guard let first = order.firstIndex(where: { $0 === front.window }),
                  let second = order.firstIndex(where: { $0 === back.window })
            else { return false }
            return first < second
        }
        func modelIndex(of id: UUID?, in session: WindowSession) -> Int? {
            guard let window = session.windows.first(where: { $0.id == id }) else { return nil }
            return model.windows.firstIndex { CFEqual($0.element, window.candidate.element) }
        }
        let sourceSelected = modelIndex(of: source.session.selectedID, in: source.session)
        var failures: [String] = []

        begin()
        guard button != nil, transfer.isActive else { return ["tab reveal fixture could not start a tab drag"] }
        move(overlap)
        if !model.focusedWindows.isEmpty || !inFront(source, of: destination)
            || destinationChrome.windowDropPanel?.isVisible == true
        {
            failures.append(
                "a workspace hidden behind the tab's own workspace took the tab where they overlap: "
                    + "focused \(model.focusedWindows), source front \(inFront(source, of: destination)), "
                    + "marker \(destinationChrome.windowDropPanel?.isVisible == true)"
            )
        }
        move(destinationOnly)
        if !inFront(destination, of: source) || model.focusedWindows != [2]
            || destinationChrome.windowDropPanel?.isVisible != true
        {
            failures.append(
                "a tab dragged over a workspace behind did not bring it and its windows forward: "
                    + "front \(inFront(destination, of: source)), focused \(model.focusedWindows)"
            )
        }
        move(overlap)
        if !inFront(destination, of: source) || model.focusedWindows != [2]
            || destinationChrome.windowDropPanel?.isVisible != true
        {
            failures.append(
                "the workspace brought forward lost the overlap to the one behind it: \(model.focusedWindows)"
            )
        }
        move(sourceOnly)
        if !inFront(source, of: destination) || model.focusedWindows.count < 2
            || model.focusedWindows.last != sourceSelected
        {
            failures.append("moving the tab back did not bring its own workspace forward: \(model.focusedWindows)")
        }
        move(destinationOnly)
        model.focusedWindows.removeAll()
        end(destinationOnly, cancelled: true)
        if transfer.isActive || !inFront(source, of: destination) || model.focusedWindows.last != sourceSelected
            || !transfers.isEmpty || source.session.windows.count != 2
            || destinationChrome.windowDropPanel?.isVisible == true
        {
            failures.append("a cancelled tab drag left the workspace it passed over in front: \(model.focusedWindows)")
        }

        model.focusedWindows.removeAll()
        begin()
        move(destinationOnly)
        end(destinationOnly, cancelled: false)
        if transfer.isActive || transfers.count != 1 || transfers.first?.0 !== source
            || transfers.first?.1 !== destination
            || modelIndex(of: destination.session.selectedID, in: destination.session) != 0
            || source.session.windows.count != 1
        {
            failures.append("dropping a tab on another workspace did not move it there")
        }
        if !inFront(destination, of: source) || model.focusedWindows.last != 0 {
            failures.append(
                "the workspace that received a tab was not left in front with the moved window: \(model.focusedWindows)"
            )
        }

        // Both workspaces have a pane at the overlap; moving the pointer there must not raise the source's overlay.
        source.session.setSplit(true)
        destination.session.setSplit(true)
        begin()
        move(sourceOnly)
        move(destinationOnly)
        move(overlap)
        func highlighted(in chrome: WorkspaceChromeView) -> [NSView] {
            chrome.gridAreas.filter { $0.subviews.contains { $0 is WorkspaceTabDropOverlay && !$0.isHidden } }
        }
        let expected = destinationChrome.gridAreas.filter {
            destination.window.convertToScreen($0.convert($0.bounds, to: nil)).contains(overlap)
        }
        if !highlighted(in: chrome).isEmpty || expected.count != 1 || highlighted(in: destinationChrome) != expected {
            failures.append("overlapping split workspaces did not highlight just the frontmost drop pane")
        }
        end(overlap, cancelled: true)
        if !highlighted(in: destinationChrome).isEmpty || !highlighted(in: chrome).isEmpty {
            failures.append("cancelling a tab transfer left a pane highlighted")
        }
        return failures
    }

    /// A drop does not activate WindowDock, which would bring every workspace forward; it only makes the destination
    /// key. Whether or not WindowDock was active at the drop, the destination must be the workspace that comes back
    /// when WindowDock is activated again, e.g. with Cmd+Tab. Changes the active application, so it runs in the
    /// `--activation-only` harness.
    static func runTabTransferKeyChecks() -> [String] {
        let model = Model(windowCount: 4)
        let source = WorkspaceController(name: "Key source", access: access(for: model))
        let destination = WorkspaceController(name: "Key destination", access: access(for: model))
        defer {
            for controller in [source, destination] {
                controller.hideTabTransferTargets()
                controller.quitting = true
                controller.window.orderOut(nil)
            }
        }
        func settle(_ seconds: TimeInterval = 0.5, until condition: () -> Bool = { false }) {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition(), Date() < deadline {
                if let event = NSApp.nextEvent(
                    matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true
                )
                {
                    NSApp.sendEvent(event)
                }
            }
        }
        guard let visible = NSScreen.main?.visibleFrame,
              let chrome = source.window.contentView as? WorkspaceChromeView
        else {
            return ["tab drop key fixture could not find its screen or content"]
        }
        source.window.setFrame(
            NSRect(x: visible.minX + 40, y: visible.minY + 40, width: 500, height: 400), display: true
        )
        destination.window.setFrame(source.window.frame.offsetBy(dx: 560, dy: 0), display: true)
        source.session.add(
            (0 ..< 3).map {
                WindowCandidate(element: model.windows[$0].element, application: .current, title: "Moved \($0)")
            }
        )
        destination.session.add(
            WindowCandidate(element: model.windows[3].element, application: .current, title: "Destination")
        )
        let dropPoint = NSPoint(x: destination.window.frame.midX, y: destination.window.frame.midY)
        let transfer = WorkspaceTabTransfer { [source, destination] }
        transfer.attach(source)
        transfer.attach(destination)
        let activation = WorkspaceActivation { [source, destination] }
        activation.latestClick = { nil }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let helper: ActivationHelperProcess
        switch ActivationHelperProcess.launch() {
        case .success(let launched): helper = launched
        case .failure(let failure): return [failure.message]
        }
        defer { helper.terminate() }
        settle(0.5)
        let pid = ProcessInfo.processInfo.processIdentifier
        // NSApp.deactivate() does not give up activation, so the helper takes it.
        func setActive(_ active: Bool) -> Bool {
            if active, !NSApp.isActive {
                helper.send("yield \(pid)")
                settle(0.3)
                NSApp.activate(ignoringOtherApps: true)
                settle(2) { NSApp.isActive }
            } else if !active, NSApp.isActive {
                _ = WindowAccess.activateFrontWindowOnly(helper.pid)
                settle(2) { !NSApp.isActive }
            }
            return NSApp.isActive == active
        }
        func inFront(_ front: WorkspaceController, of back: WorkspaceController) -> Bool {
            let order = NSApp.orderedWindows
            guard let first = order.firstIndex(where: { $0 === front.window }),
                  let second = order.firstIndex(where: { $0 === back.window })
            else { return false }
            return first < second
        }

        var failures: [String] = []
        for activeAtDrop in [true, false] {
            let state = activeAtDrop ? "active" : "inactive"
            guard setActive(true) else {
                failures.append("tab drop key fixture could not activate WindowDock")
                continue
            }
            destination.window.orderFrontRegardless()
            source.window.makeKeyAndOrderFront(nil)
            settle(2) { source.window.isKeyWindow }
            guard source.window.isKeyWindow, setActive(activeAtDrop) else {
                failures.append("tab drop key fixture could not make the source key while WindowDock was \(state)")
                continue
            }
            settle(0.3)
            chrome.layoutSubtreeIfNeeded()
            guard
                let button = (chrome.tabs.arrangedSubviews.first as? WorkspaceTabGroup)?
                    .arrangedSubviews.first as? WorkspaceTabButton
            else {
                failures.append("tab drop key fixture could not find a tab to drag")
                continue
            }
            let count = source.session.windows.count
            let token = UUID().uuidString
            board.clearContents()
            board.setString(token, forType: workspaceTabDragType)
            button.onDragBegin?(button, token, NSPoint(x: 10, y: 10), NSImage(size: NSSize(width: 100, height: 28)))
            button.onDragMove?(board, dropPoint)
            button.onDragEnd?(board, dropPoint, false)
            guard source.session.windows.count == count - 1 else {
                failures.append("tab drop key fixture could not drop a tab while WindowDock was \(state)")
                continue
            }
            let operations = model.operations.count
            settle()
            if model.operations.dropFirst(operations).contains(where: { if case .raise = $0 { true } else { false } }) {
                failures.append(
                    "a tab dropped while WindowDock was \(state) raised the workspace again after its windows "
                        + "were handed focus, which can order the frame above them"
                )
            }
            guard setActive(false), setActive(true) else {
                failures.append("tab drop key fixture could not switch WindowDock away and back")
                continue
            }
            activation.applicationDidBecomeActive()
            settle()
            if activation.activeController !== destination || !inFront(destination, of: source) {
                failures.append(
                    "after a tab was dropped while WindowDock was \(state), activating WindowDock again "
                        + "brought back the workspace the tab came from"
                )
            }
        }
        return failures
    }

    /// Releasing a tab moves its window back to where it was. Its pane must stop showing through the workspace first,
    /// or what is behind the workspace shows there until the tab is gone; the other panes stay shown.
    private static func runRemovalApertureChecks() -> [String] {
        var failures: [String] = []
        func shownWhileRestoring(_ index: Int, in session: WindowSession, _ model: Model) -> (Bool, Set<UUID>?) {
            guard
                let id = session.windows.first(where: {
                    CFEqual($0.candidate.element, model.windows[index].element)
                })?.id
            else { return (false, nil) }
            var shown: Set<UUID>?
            model.onSetFrame = { moved, frame in
                if moved == index, frame == model.windows[index].originalFrame { shown = Set(model.paneFrames.keys) }
            }
            defer { model.onSetFrame = nil }
            return (session.remove(id), shown)
        }

        let (single, singleModel) = fixture(registering: [0])
        guard singleModel.paneFrames.count == 1 else { return ["removal aperture fixture did not show its tab"] }
        let (removedLast, shownForLast) = shownWhileRestoring(0, in: single, singleModel)
        if !removedLast || shownForLast != [] || !singleModel.paneFrames.isEmpty {
            failures.append(
                "removing the last tab moved its window away while the workspace still showed through to it: "
                    + "\(shownForLast.map { "\($0.count) panes" } ?? "not restored")"
            )
        }

        let (split, splitModel) = fixture(registering: [0, 1, 3])
        split.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        guard let left = split.cells[0], let right = split.cells[1], splitModel.paneFrames.count == 2,
              let leftIndex = splitModel.windows.firstIndex(where: { window in
                  split.windows.contains { $0.id == left && CFEqual($0.candidate.element, window.element) }
              })
        else { return failures + ["removal aperture fixture could not show two panes"] }
        let (removedPane, shownForPane) = shownWhileRestoring(leftIndex, in: split, splitModel)
        if !removedPane || shownForPane != [right] {
            failures.append(
                "removing a split pane's tab did not stop showing only that pane before moving its window: "
                    +
                    "\(shownForPane.map { $0.contains(left) ? "still shown" : "\($0.count) panes shown" } ?? "not restored")"
            )
        }

        let (failing, failingModel) = fixture(registering: [0])
        failingModel.failedMinimizations.insert(0)
        let (removedFailing, _) = shownWhileRestoring(0, in: failing, failingModel)
        if removedFailing || failing.windows.count != 1
            || failing.selectedID.map({ failingModel.paneFrames[$0] }) != .some(failingModel.target)
        {
            failures.append("a tab whose window could not be restored was not shown in its pane again")
        }
        return failures
    }

    static func runEmptyWorkspaceDeletionChecks() -> [String] {
        var failures: [String] = []
        var controllers: [WorkspaceController] = []
        defer {
            for controller in controllers {
                controller.quitting = true
                controller.window.orderOut(nil)
                SavedLayout.remove(named: controller.name)
            }
        }
        func makeController(_ name: String, model: Model) -> WorkspaceController {
            let controller = WorkspaceController(name: "\(name)-\(UUID())", access: access(for: model))
            controller.returnsDisplacedWindows = false
            controllers.append(controller)
            return controller
        }
        func candidate(_ model: Model, _ index: Int = 0) -> WindowCandidate {
            WindowCandidate(element: model.windows[index].element, application: .current, title: "Empty probe \(index)")
        }
        func settle() { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }

        let model = Model(windowCount: 2)
        let controller = makeController("Empty policy", model: model)
        var deletions = 0
        controller.onAutoDelete = { _ in deletions += 1 }
        controller.session.add(candidate(model))
        controller.removeSelected()
        SavedLayout.upsert([SavedWorkspace(name: controller.name, windows: [])])
        settle()
        if deletions != 0 || !SavedLayout.load().contains(where: { $0.name == controller.name }) {
            failures.append("empty-workspace deletion was enabled by default")
        }

        controller.deletesWhenEmpty = true
        controller.session.add(candidate(model))
        settle()
        if deletions != 0 { failures.append("a refilled workspace was deleted by a queued empty-state check") }
        controller.session.add(candidate(model, 1))
        controller.removeSelected()
        settle()
        if deletions != 0 { failures.append("a workspace was deleted while it still had a tab") }
        controller.removeSelected()
        if deletions != 0 { failures.append("empty-workspace deletion ran before tab removal completed") }
        controller.deletesWhenEmpty = false
        settle()
        if deletions != 0 { failures.append("disabling auto-delete did not cancel its queued deletion") }
        controller.deletesWhenEmpty = true
        settle()
        if deletions != 1 || !controller.session.windows.isEmpty
            || SavedLayout.load().contains(where: { $0.name == controller.name })
        {
            failures.append("an emptied workspace was not deleted when the option was enabled")
        }
        let previousDeletions = deletions
        controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        settle()
        if deletions != previousDeletions { failures.append("an empty workspace requested deletion more than once") }

        let transferModel = Model(windowCount: 1)
        let source = makeController("Empty transfer source", model: transferModel)
        let destination = makeController("Empty transfer destination", model: transferModel)
        source.deletesWhenEmpty = true
        destination.deletesWhenEmpty = true
        source.window.orderFrontRegardless()
        destination.window.orderFrontRegardless()
        var transferFinished = false
        var sourceDeleted = false
        source.onAutoDelete = { _ in
            if !transferFinished { failures.append("the source was deleted before tab transfer finished") }
            sourceDeleted = true
        }
        destination
            .onAutoDelete = { _ in failures.append("a fresh empty workspace or the transfer destination was deleted") }
        destination.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        settle()
        source.session.add(candidate(transferModel))
        let transferred = source.session.windows[0]
        guard source.session.transferWindow(transferred.id, to: destination.session) else {
            return failures + ["empty-workspace fixture could not transfer its last tab"]
        }
        SavedLayout.upsert([
            SavedWorkspace(name: source.name, windows: []),
            SavedWorkspace(name: destination.name, windows: [
                SavedWindow(bundleID: "test.empty-workspace", title: "Transferred", frame: transferred.originalFrame)
            ]),
        ])
        transferFinished = true
        settle()
        if !sourceDeleted || source.window.isVisible || !destination.window.isVisible
            || destination.session.windows.first?.id != transferred.id
            || destination.session.windows.first?.originalFrame != transferred.originalFrame
            || !transferModel.closeRequests.isEmpty
            || SavedLayout.load().contains(where: { $0.name == source.name })
            || !SavedLayout.load().contains(where: { $0.name == destination.name && $0.windows.count == 1 })
        {
            failures.append("last-tab transfer did not delete only the source and preserve the transferred window")
        }

        let closingModel = Model(windowCount: 1)
        let closing = makeController("Empty after close", model: closingModel)
        closing.deletesWhenEmpty = true
        var closedDeletions = 0
        closing.onAutoDelete = { _ in closedDeletions += 1 }
        closing.session.add(candidate(closingModel))
        let id = closing.session.windows[0].id
        closingModel.failedMinimizations.insert(0)
        closing.session.remove(id, closeWindow: false)
        settle()
        if closedDeletions != 0 || closing.session.windows.isEmpty {
            failures.append("a failed release deleted the workspace or its last tab")
        }
        closingModel.failedMinimizations.removeAll()
        closingModel.listedWindows = [0]
        closing.session.remove(id, closeWindow: true)
        settle()
        if closedDeletions != 0 || closing.session.windows.isEmpty {
            failures.append("a close awaiting a save decision deleted the workspace")
        }
        closingModel.probeErrors[0] = .invalidUIElement
        closingModel.listedWindows = []
        closing.session.pruneClosedWindows()
        settle()
        if closedDeletions != 0 { failures.append("a single missing-window sample deleted the workspace") }
        closing.session.pruneClosedWindows()
        settle()
        if closedDeletions != 1 { failures.append("a workspace whose last window closed was not deleted") }

        destination.session.remove(transferred.id, closeWindow: false)
        destination.quitting = true
        settle()
        return failures
    }

    /// A registered app's new windows join their workspace in the background; windows that already existed,
    /// were released, belong elsewhere, are awaited by a launcher, or appeared while the workspace was paused don't.
    /// Watching an app that doesn't answer for new windows fails after a wait, so it must not be retried on every poll.
    static func runUnresponsiveAutoGroupChecks() -> [String] {
        final class Hang: @unchecked Sendable {
            private let lock = NSLock()
            private var hanging = true
            var isHanging: Bool {
                get { lock.withLock { hanging } }
                set { lock.withLock { hanging = newValue } }
            }
        }
        let hang = Hang()
        var client = access(for: Model(windowCount: 1))
        client.allWindowIDs = { _ in [] }
        client.probe = { _ in
            guard hang.isHanging else { return WindowProbeResult(error: .success, title: "") }
            Thread.sleep(forTimeInterval: 0.25)
            return WindowProbeResult(error: .cannotComplete, title: nil)
        }
        var attempts = 0
        var observed = false
        client.observeWindowCreation = { _, _ in
            attempts += 1
            if hang.isHanging {
                Thread.sleep(forTimeInterval: 0.25)
                return nil
            }
            observed = true
            return NSObject()
        }
        let controller = WorkspaceController(name: "Unresponsive auto group", access: client)
        let coordinator = AutoGroupCoordinator(access: client, controllers: { [controller] })
        coordinator.runningApplications = { [.current] }
        coordinator.bundleIdentifier = { _ in "test.unresponsive" }
        coordinator.readsWindowsInBackground = false
        coordinator.closedWorkspaces = { [] }
        controller.autoGroupBundleIDs = ["test.unresponsive"]
        defer {
            coordinator.stop()
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        var failures: [String] = []
        for _ in 0 ..< 4 { coordinator.poll() }
        if attempts != 1 {
            failures.append("polling waited \(attempts) times to watch an app that doesn't answer for new windows")
        }
        hang.isHanging = false
        let deadline = Date().addingTimeInterval(6)
        while !observed, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            coordinator.poll()
        }
        if !observed { failures.append("an app that answers again was not watched for new windows") }
        return failures
    }

    static func runAutoGroupChecks() -> [String] {
        var failures: [String] = []
        let bundleID = "test.autogroup"
        let model = Model(windowCount: 16)
        var client = access(for: model)
        client.isTrusted = { true }
        client.allWindowIDs = { _ in [] }
        var creationHandlers: [(AXUIElement) -> Void] = []
        client.observeWindowCreation = { _, handler in
            creationHandlers.append(handler)
            return NSObject()
        }
        var controllers: [WorkspaceController] = []
        let coordinator = AutoGroupCoordinator(access: client, controllers: { controllers })
        coordinator.runningApplications = { [.current] }
        coordinator.bundleIdentifier = { _ in bundleID }
        coordinator.readsWindowsInBackground = false
        var closed: [SavedWorkspace] = []
        var closedUpdates: [(name: String, ids: [String])] = []
        coordinator.closedWorkspaces = { closed }
        coordinator.updateClosedWorkspace = { closedUpdates.append(($0, $1)) }
        var saves = 0
        coordinator.save = { _ in saves += 1 }
        var confirmations: [AutoGroupConfirmation] = []
        var answer: Bool? = false
        coordinator.confirm = {
            confirmations.append($0)
            return answer
        }
        defer {
            coordinator.stop()
            for controller in controllers {
                controller.quitting = true
                controller.window.orderOut(nil)
            }
        }
        func makeController(_ name: String) -> WorkspaceController {
            let controller = WorkspaceController(name: "\(name) \(UUID())", access: client)
            controller.returnsDisplacedWindows = false
            controller.autoGrouping = coordinator
            controller.window.setFrame(NSRect(x: 160, y: 160, width: 900, height: 600), display: false)
            controllers.append(controller)
            return controller
        }
        func candidate(_ index: Int) -> WindowCandidate {
            WindowCandidate(element: model.windows[index].element, application: .current, title: "Auto \(index)")
        }
        func pump(_ seconds: TimeInterval = 1.2, until condition: () -> Bool = { false }) {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition(), Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
        }
        func reportCreation(_ index: Int) {
            for handler in creationHandlers { handler(model.windows[index].element) }
        }
        func open(_ index: Int) {
            model.listedWindows.append(index)
            reportCreation(index)
        }
        func id(of index: Int, in controller: WorkspaceController) -> UUID? {
            controller.session.windows.first { CFEqual($0.candidate.element, model.windows[index].element) }?.id
        }
        func event(in window: NSWindow) -> NSEvent {
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            )!
        }
        func tabMenu(_ controller: WorkspaceController, _ tab: Int) -> NSMenu? {
            guard let chrome = controller.window.contentView as? WorkspaceChromeView else { return nil }
            chrome.layoutSubtreeIfNeeded()
            let menu = chrome.tabs.arrangedSubviews.compactMap {
                ($0 as? WorkspaceTabGroup)?.arrangedSubviews.first as? NSButton
            }.first { $0.tag == tab }?.menu(for: event(in: controller.window))
            menu?.update()
            return menu
        }
        let toggleTitle = L("「%@」の新しいウィンドウを自動でこのワークスペースに追加", NSRunningApplication.current.localizedName ?? L("対象アプリ"))
        func shows(_ text: String, in controller: WorkspaceController) -> Bool {
            guard let chrome = controller.window.contentView as? WorkspaceChromeView else { return false }
            // A warning is the tab bar mark's hover text; every notice is also the settings button's help.
            return chrome.currentNoticeText == text || chrome.permissionButton.toolTip == L("権限設定\n%@", text)
        }

        let first = makeController("Auto group")
        first.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        first.session.add(candidate(1))
        model.listedWindows = [0, 1]
        coordinator.register([bundleID], in: first)
        if confirmations.count != 1 || confirmations.first?.existingWindowCount != 1
            || confirmations.first?.moves.isEmpty != true
        {
            failures.append("registering did not offer the app's one unmanaged open window: \(confirmations)")
        }
        if first.autoGroupBundleIDs != [bundleID] || saves == 0 || creationHandlers.isEmpty {
            failures.append("registering did not save the rule and watch the app's new windows")
        }
        if first.session.windows.count != 1 {
            failures.append("declining to add open windows still added them")
        }

        reportCreation(0)
        pump()
        if first.session.windows.count != 1 { failures.append("a window open before registration was collected") }

        coordinator.selectsAddedWindows = false
        let selected = first.session.selectedID
        model.operations.removeAll()
        model.focusedWindows.removeAll()
        open(3)
        pump(2) { id(of: 3, in: first) != nil }
        if let added = id(of: 3, in: first) {
            if first.session.cells != [selected, added] {
                failures.append("a collected window did not fill the empty pane: \(first.session.cells)")
            }
            if first.session.selectedID != selected || model.operations.contains(.raise(3))
                || !model.focusedWindows.isEmpty
            {
                failures.append("a window collected with switching off was selected, raised or focused")
            }
            first.session.remove(added, closeWindow: false)
            pump(0.1)
            reportCreation(3)
            pump()
            if id(of: 3, in: first) != nil { failures.append("a released window was collected again") }
        } else {
            failures.append("a registered app's new window was not collected")
        }

        coordinator.selectsAddedWindows = true
        first.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        model.focusedWindows.removeAll()
        open(14)
        pump(2) { id(of: 14, in: first) != nil }
        let shownFirst = id(of: 14, in: first)
        if let shownFirst {
            if first.session.selectedID != shownFirst || first.session.cells != [selected, shownFirst]
                || model.focusedWindows.last != 14
            {
                failures.append(
                    "a window collected with switching on did not fill the empty pane, get selected and focused: "
                        + "cells \(first.session.cells), focused \(model.focusedWindows)"
                )
            }
        } else {
            failures.append("a registered app's new window was not collected with switching on")
        }
        open(15)
        pump(2) { id(of: 15, in: first) != nil }
        if let shownSecond = id(of: 15, in: first) {
            if first.session.selectedID != shownSecond || first.session.cells != [selected, shownSecond]
                || model.focusedWindows.last != 15
            {
                failures.append(
                    "a window collected with switching on did not replace the active pane's tab and get focused: "
                        + "cells \(first.session.cells), focused \(model.focusedWindows)"
                )
            }
            first.session.remove(shownSecond, closeWindow: false)
        } else {
            failures.append("a second new window was not collected with switching on")
        }
        if let shownFirst { first.session.remove(shownFirst, closeWindow: false) }
        coordinator.selectsAddedWindows = false
        first.session.setGrid(.single)
        if let selected { first.session.select(selected) }
        pump(0.1)

        let other = makeController("Auto group other")
        other.session.add(candidate(4))
        open(4)
        pump()
        if id(of: 4, in: first) != nil || id(of: 4, in: other) == nil {
            failures.append("a window managed by another workspace was collected")
        }

        let reservation = first.session.reserveLaunch(of: bundleID)
        open(5)
        pump()
        if id(of: 5, in: first) != nil { failures.append("a window awaited by a new-tab launcher was collected") }
        first.session.releaseLaunch(reservation)

        model.windows[6].fullScreen = true
        open(2)
        open(6)
        pump()
        if id(of: 2, in: first) != nil || id(of: 6, in: first) != nil {
            failures.append("a new minimized or full-screen window was collected")
        }

        first.collectRestoration(SavedWorkspace(name: first.name, windows: []), excluding: []) { _ in }
        if !first.isRestoring || first.acceptsAutomaticWindows {
            failures.append("a restore prompt did not pause automatic grouping")
        }
        if let menu = tabMenu(first, 0) {
            if menu.item(withTitle: toggleTitle)?.isEnabled != false
                || menu.item(withTitle: L("別のアプリを選ぶ…"))?.isEnabled != false
            {
                failures.append("automatic grouping could be changed during a restore prompt")
            }
        } else {
            failures.append("auto-group fixture could not open a tab menu")
        }
        open(7)
        pump()
        if id(of: 7, in: first) != nil { failures.append("a window opened during a restore prompt was collected") }
        if let prompt = first.session.tabIDs.first(where: first.session.isStartPage) {
            first.session.remove(prompt, closeWindow: false)
        }
        pump(0.1)
        reportCreation(7)
        pump()
        if first.isRestoring || id(of: 7, in: first) != nil {
            failures.append("a window opened while paused was collected after resuming")
        }
        open(8)
        pump(2) { id(of: 8, in: first) != nil }
        if id(of: 8, in: first) == nil { failures.append("automatic grouping did not resume after a restore prompt") }

        let tabCount = first.session.windows.count
        let toggle = tabMenu(first, 0)?.item(withTitle: toggleTitle)
        let groupingItems = (first.window.contentView as? WorkspaceChromeView)?.autoGroupMenuItems?(0)
        if groupingItems?.map(\.title) != [toggleTitle, L("別のアプリを選ぶ…")] {
            failures.append("a managed tab did not offer just app-wide collection and the app chooser")
        }
        if toggle?.state != .on || toggle?.isEnabled != true {
            failures.append("the tab menu did not show its app as collected")
        }
        if let toggle, let action = toggle.action { NSApp.sendAction(action, to: toggle.target, from: toggle) }
        if !first.autoGroupBundleIDs.isEmpty || first.session.windows.count != tabCount {
            failures.append("turning off collection from the tab menu did not keep the tabs and remove only the rule")
        }
        let off = tabMenu(first, 0)?.item(withTitle: toggleTitle)
        if off?.state != .off { failures.append("the tab menu still showed an unregistered app as collected") }
        confirmations.removeAll()
        answer = false
        if let off, let action = off.action { NSApp.sendAction(action, to: off.target, from: off) }
        if first.autoGroupBundleIDs != [bundleID] || confirmations.count != 1 {
            failures.append("turning on collection from the tab menu did not register the app")
        }
        first.session.newTab()
        if let blank = first.session.tabIDs.lastIndex(where: first.session.isStartPage) {
            let menu = tabMenu(first, blank)
            if menu?.item(withTitle: L("新しいウィンドウを自動で追加するアプリを選ぶ…"))?.isEnabled != true
                || menu?.items.contains(where: { $0.title.hasPrefix("「") }) == true
            {
                failures.append("a blank tab's menu did not offer only choosing apps to collect")
            }
            first.session.remove(first.session.tabIDs[blank], closeWindow: false)
        }

        model.listedWindows = [0, 1, 3, 8]
        let second = makeController("Auto group second")
        confirmations.removeAll()
        answer = true
        coordinator.register([bundleID], in: second)
        if confirmations.count != 1 || confirmations.first?.moves.map { $0.from } != [first.name]
            || confirmations.first?.existingWindowCount != 2
        {
            failures.append("moving an app to another workspace was not confirmed with its source and windows")
        }
        if !first.autoGroupBundleIDs.isEmpty || second.autoGroupBundleIDs != [bundleID]
            || id(of: 0, in: second) == nil || id(of: 3, in: second) == nil
        {
            failures.append("moving an app did not move its rule or add its open windows")
        }

        model.listedWindows.append(10)
        coordinator.applicationLaunched(.current)
        pump(2) { id(of: 10, in: second) != nil }
        if id(of: 10, in: second) == nil || id(of: 10, in: first) != nil {
            failures.append("a window that appeared while its app launched was not collected by the new owner")
        }

        let closedName = "Auto group closed \(UUID())"
        closed = [SavedWorkspace(name: closedName, windows: [], autoGroupBundleIDs: ["test.closed"])]
        confirmations.removeAll()
        coordinator.register(["test.closed"], in: second)
        if confirmations.first?.moves.map { $0.from } != [closedName] || closedUpdates.last?.name != closedName
            || closedUpdates.last?.ids != [] || !second.autoGroupBundleIDs.contains("test.closed")
        {
            failures.append("moving an app from a closed workspace did not update the saved workspace")
        }
        closed = [SavedWorkspace(name: closedName, windows: [], autoGroupBundleIDs: ["test.cancel"])]
        let updates = closedUpdates.count
        answer = nil
        coordinator.register(["test.cancel"], in: second)
        if second.autoGroupBundleIDs.contains("test.cancel") || closedUpdates.count != updates {
            failures.append("cancelling a move still changed the rules")
        }
        closed = []

        let failure = InjectedFailure().localizedDescription
        model.failedRegistrations = [11, 12]
        open(11)
        pump()
        if !shows(failure, in: second) { failures.append("a window that could not be collected was not reported") }
        second.showNotice(.information("Auto group probe"))
        open(12)
        pump()
        if shows(failure, in: second) { failures.append("a repeated collection failure was reported again") }

        coordinator.unregister(bundleID, from: second)
        let secondTabs = second.session.windows.count
        open(13)
        pump()
        if second.autoGroupBundleIDs != ["test.closed"] || second.session.windows.count != secondTabs
            || id(of: 13, in: first) != nil
        {
            failures.append("unregistering did not stop collection while keeping the tabs")
        }

        // The editor lists this workspace's apps checked, and saving changes several apps at once.
        let edited = makeController("Auto group edit")
        edited.autoGroupBundleIDs = ["test.edit.keep", "test.edit.drop"]
        let textEdit = "com.apple.TextEdit"
        second.autoGroupBundleIDs.append(textEdit)
        coordinator.recentApplications = { [textEdit: Date()] }
        let choices = coordinator.applicationChoices(for: edited)
        if choices.map(\.bundleID) != ["test.edit.keep", "test.edit.drop", textEdit]
            || choices.map(\.selected) != [true, true, false] || choices.last?.registeredIn != second.name
        {
            failures.append("the app editor did not list registered apps checked before other apps: \(choices)")
        }
        let list = AutoGroupApplicationList(choices: choices)
        list.checkbox(for: "test.edit.drop")?.state = .off
        list.checkbox(for: textEdit)?.state = .on
        list.add(["test.edit.new", "test.edit.keep"])
        if list.selectedBundleIDs != ["test.edit.keep", textEdit, "test.edit.new"] || list.frame.width < 300
            || list.frame.height > 340
        {
            failures.append("the app editor did not track checked and added apps: \(list.selectedBundleIDs)")
        }
        confirmations.removeAll()
        answer = nil
        if coordinator.setApplications(list.selectedBundleIDs, for: edited)
            || edited.autoGroupBundleIDs != ["test.edit.keep", "test.edit.drop"]
            || !second.autoGroupBundleIDs.contains(textEdit)
        {
            failures.append("cancelling the app editor's move still changed the rules")
        }
        answer = false
        if !coordinator.setApplications(list.selectedBundleIDs, for: edited)
            || Set(edited.autoGroupBundleIDs) != ["test.edit.keep", textEdit, "test.edit.new"]
            || second.autoGroupBundleIDs.contains(textEdit) || confirmations.count != 2
        {
            failures
                .append(
                    "saving the app editor did not add, move and remove apps together: \(edited.autoGroupBundleIDs)"
                )
        }
        let dropped = edited.autoGroupBundleIDs.filter { $0 != "test.edit.keep" }
        if !coordinator.setApplications(["test.edit.keep"], for: edited) || edited
            .autoGroupBundleIDs != ["test.edit.keep"]
            || !shows(L("%@の自動追加を止めました。追加済みのタブは残ります。", AutoGroupApplication.names(dropped)), in: edited)
            || coordinator.setApplications(["test.edit.keep"], for: edited)
        {
            failures.append("unchecking several apps did not stop them together or reported an unchanged list")
        }
        let workspaceMenu = (edited.window.contentView as? WorkspaceChromeView)?.workspaceMenu?()
        workspaceMenu?.update()
        if workspaceMenu?.items.first(where: { $0.title == L("新しいウィンドウを自動で追加するアプリ…") })?.isEnabled != true {
            failures.append("the workspace menu did not offer editing the apps whose new windows are added")
        }

        let empty = makeController("Auto group empty")
        var autoDeleted = false
        empty.onAutoDelete = { _ in autoDeleted = true }
        empty.deletesWhenEmpty = true
        empty.autoGroupBundleIDs = ["test.keep"]
        empty.session.add(candidate(9))
        if let added = id(of: 9, in: empty) { empty.session.remove(added, closeWindow: false) }
        pump(0.2)
        if autoDeleted { failures.append("an empty workspace that collects apps was deleted") }
        empty.autoGroupBundleIDs = []
        pump(0.2)
        if !autoDeleted { failures.append("an empty workspace was not deleted after its last rule was removed") }

        let legacy = Data("""
        [{"name":"Legacy","autoGroupTitleRules":[{"bundleID":"filtered","titleContains":"Project"}],
          "windows":[{"bundleID":"filtered","title":"Project","frame":[[10,20],[500,400]],
                      "shortcutNumber":7,"isTabPinned":true}]}]
        """.utf8)
        let restored = try? JSONDecoder().decode([SavedWorkspace].self, from: legacy).first
        let saved = SavedWorkspace(name: "Rules", windows: [], autoGroupBundleIDs: ["a", "b"])
        if restored?.windows.first?.title != "Project" || restored?.windows.first?.isTabPinned != true
            || restored?.autoGroupBundleIDs != nil
            || (try? JSONDecoder().decode(SavedWorkspace.self, from: JSONEncoder().encode(saved)))?
            .autoGroupBundleIDs != ["a", "b"]
        {
            failures.append("saved workspaces did not keep or tolerate missing automatic-grouping rules")
        }
        return failures
    }

    static func runDisplacedWindowChecks() -> [String] {
        let (session, model) = fixture(registering: [0, 1, 3])
        session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        func modelIndex(_ id: UUID?) -> Int? {
            guard let window = session.windows.first(where: { $0.id == id }) else { return nil }
            return model.windows.firstIndex { CFEqual($0.element, window.candidate.element) }
        }
        guard let left = modelIndex(session.cells[0]), let right = modelIndex(session.cells[1]),
              let hidden = [0, 1, 3].first(where: { $0 != left && $0 != right }),
              model.windows[left].frame == model.target, model.windows[right].frame == model.rightTarget
        else { return ["displaced window fixture could not show two panes"] }
        let fitted = model.windows.map(\.frame)
        var failures: [String] = []

        model.operations.removeAll()
        session.refitDisplacedWindows()
        if !model.operations.isEmpty {
            failures.append("refitting moved or raised windows although none had left its pane: \(model.operations)")
        }

        model.windows[left].frame = CGRect(x: 0, y: 25, width: 1440, height: 875)
        model.windows[hidden].frame.origin.x += 300
        model.operations.removeAll()
        model.notices.removeAll()
        session.refitDisplacedWindows()
        if model.windows[left].frame != fitted[left]
            || session.cells[0].flatMap({ model.paneFrames[$0] }) != fitted[left]
        {
            failures.append(
                "a window maximized outside WindowDock was not fitted back into its pane: \(model.windows[left].frame)"
            )
        }
        if model.windows[hidden].frame != fitted[hidden] {
            failures.append(
                "a background tab's window moved outside WindowDock was not fitted back: \(model.windows[hidden].frame)"
            )
        }
        if model.operations.contains(where: { operation in
            if case .raise = operation { return true }
            return false
        }) {
            failures.append("refitting a displaced window raised managed windows over the external app")
        }
        if !model.notices.isEmpty {
            failures.append("refitting a displaced window showed the tab-switch hint without a WindowDock request")
        }
        if model.operations.contains(.resize(right)) || model.operations.contains(.move(right)) {
            failures.append("refitting moved a window that had stayed in its pane")
        }

        model.windows[left].minimized = true
        model.windows[hidden].minimized = true
        model.operations.removeAll()
        session.refitDisplacedWindows()
        if model.windows[left].minimized || model.windows[hidden].minimized {
            failures.append("refitting did not restore minimized windows, including a background tab")
        }
        if model.operations.contains(where: {
            if case .raise = $0 { return true }
            return false
        }) {
            failures.append("restoring minimized windows raised other managed windows")
        }

        model.windows[left].minimized = true
        model.failedMinimizations.insert(left)
        session.refitDisplacedWindows()
        if model.notices.last?.needsAttention != true {
            failures.append("a failed automatic unminimize did not report an error")
        }

        let (constrained, constrainedModel) = fixture(registering: [0])
        constrainedModel.windows[0].minimumSize.width = constrainedModel.target.width + 80
        constrainedModel.windows[0].frame.size.width = constrainedModel.windows[0].minimumSize.width
        constrained.realign()
        constrainedModel.operations.removeAll()
        constrained.refitDisplacedWindows()
        if !constrainedModel.operations.isEmpty {
            failures.append("refitting retried a known size constraint even though the window had not moved")
        }
        return failures
    }

    static func runOtherSpaceChecks() -> [String] {
        let model = Model(windowCount: 2)
        var client = access(for: model)
        var secondSpaces: Set<UInt64> = [1]
        var firstSpaces: Set<UInt64> = [1]
        var shownSpaces: Set<UInt64> = [1]
        var workspaceWindowID: CGWindowID?
        var queryFails = false
        var spaceQueries = 0
        // Managed windows the window server lists on screen; nil lists all of them.
        var onScreen: Set<CGWindowID>?
        client.windowID = { element in
            (try? model.index(of: element)).map { CGWindowID($0 + 1001) }
        }
        client.spaceSnapshot = { ids in
            spaceQueries += 1
            if queryFails { throw InjectedFailure() }
            return WindowSpaceSnapshot(
                windows: Dictionary(uniqueKeysWithValues: ids.map { id in
                    (id, id == workspaceWindowID ? [1] : id == 1002 ? secondSpaces : firstSpaces)
                }),
                shown: shownSpaces
            )
        }
        let controller = WorkspaceController(name: "Other Space", access: client)
        workspaceWindowID = CGWindowID(controller.window.windowNumber)
        controller.spaceGroup.windowServerWindows = {
            model.windows.enumerated().compactMap { index, window in
                let id = CGWindowID(index + 1001)
                guard onScreen?.contains(id) ?? true else { return nil }
                return WindowServerWindow(
                    id: id, processID: ProcessInfo.processInfo.processIdentifier, frame: window.frame, layer: 0
                )
            }
        }
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        controller.window.orderFrontRegardless()
        controller.session.add(model.windows.map {
            WindowCandidate(element: $0.element, application: .current, title: "Space probe")
        })
        controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        func settle(_ duration: TimeInterval = 0.7) {
            RunLoop.current.run(until: Date().addingTimeInterval(duration))
        }
        func buttons(_ view: NSView) -> [WorkspaceTabButton] {
            (view as? WorkspaceTabButton).map { [$0] } ?? view.subviews.flatMap(buttons)
        }
        func marked() -> Bool {
            guard let view = controller.window.contentView else { return false }
            view.layoutSubtreeIfNeeded()
            return buttons(view).contains {
                $0.accessibilityHelp()?.contains(L("別のデスクトップにあります")) == true
                    && $0.otherSpaceIndicator?.isHidden == false && $0.otherSpaceIndicator?.image != nil
                    && $0.otherSpaceIndicator.map { $0.superview?.bounds.contains($0.frame) == true } == true
            }
        }
        settle()
        let localID = controller.session.windows[0].id
        let remoteID = controller.session.windows[1].id
        controller.session.select(localID)
        var failures: [String] = []
        do {
            let number = CGWindowID(controller.window.windowNumber)
            let snapshot = try WindowAccess.spaceSnapshot(for: [number])
            if snapshot.windows[number]?.isEmpty != false
                || snapshot.windows[number]?.isDisjoint(with: snapshot.shown) != !controller.window.isOnActiveSpace {
                failures.append("native Space membership disagreed with the fixture's active-Space state")
            }
        } catch {
            failures.append("native Space membership query failed: \(error)")
        }
        secondSpaces = [2]
        shownSpaces = [2]
        controller.refreshWindowSpaces()
        let cellsBeforeRemoteSelection = controller.session.cells
        model.focusedWindows.removeAll()
        // Clicking the tab in the workspace's own tab bar.
        controller.session.select(remoteID, activate: true)
        if !model.focusedWindows.contains(1) {
            failures.append("selecting a tab on another desktop did not focus its window")
        }
        if controller.session.selectedID != localID || controller.session.cells != cellsBeforeRemoteSelection {
            failures.append("selecting a tab on another desktop changed the workspace's selected tab or panes")
        }
        controller.session.setGrid(WorkspaceGridSize(columns: 1, rows: 1))
        model.focusedWindows.removeAll()
        controller.cycleTabs(1)
        if controller.session.selectedID != localID || model.focusedWindows != [1] {
            failures
                .append("next tab did not focus the window on the other desktop while leaving the local pane intact")
        }
        controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        controller.session.select(localID)
        controller.refreshWindowSpaces()
        func orderedTabButtons(_ view: NSView) -> [WorkspaceTabButton] {
            buttons(view).filter { !$0.isHiddenOrHasHiddenAncestor }
                .sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        }
        func contextMenu(of button: NSButton) -> NSMenu? {
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: button.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1,
                pressure: 1
            ).flatMap { button.menu(for: $0) }
        }
        if let chrome = controller.window.contentView as? WorkspaceChromeView,
           let remoteIndex = controller.session.tabEntries.firstIndex(of: remoteID) {
            chrome.layoutSubtreeIfNeeded()
            let tabButtons = orderedTabButtons(chrome)
            let menu = tabButtons.indices.contains(remoteIndex) ? contextMenu(of: tabButtons[remoteIndex]) : nil
            menu?.update()
            if menu?.items.first(where: { $0.title == L("配置を入れ替え") })?.isEnabled != false {
                failures.append("a tab on another desktop could still be moved into a pane from its menu")
            }
            let cellsBeforeMove = controller.session.cells
            controller.session.moveWindow(remoteID, toCell: 0)
            if controller.session.cells != cellsBeforeMove {
                failures.append("a tab on another desktop was moved into a pane")
            }
        }
        firstSpaces = [2]
        shownSpaces = [2]
        controller.refreshWindowSpaces()
        if controller.window.isVisible {
            failures.append("the workspace stayed visible after its last managed window left its Space")
        }
        controller.syncIfVisible()
        settle(0.3)
        // Stands for the paths that bring the workspace forward, such as activation and pane clicks.
        controller.window.orderFront(nil)
        if controller.window.isVisible {
            failures.append("the workspace was brought forward on a Space it had been hidden from")
        }
        firstSpaces = [1]
        shownSpaces = [1]
        onScreen = [1002]
        controller.refreshWindowSpaces()
        if controller.window.isVisible {
            failures.append("the workspace reappeared before its Space was actually shown")
        }
        onScreen = nil
        controller.refreshWindowSpaces()
        if !controller.window.isVisible {
            failures.append("the workspace did not reappear after a managed window returned to its Space")
        }
        // A minimized window, or one of a hidden app, is reported on no Space.
        firstSpaces = []
        controller.refreshWindowSpaces()
        if !controller.window.isVisible {
            failures.append("the workspace hid while its only window on its Space was reported on no Space")
        }
        firstSpaces = [1]
        shownSpaces = [1]
        model.windows[1].frame.origin.x += 90
        let elsewhere = model.windows[1].frame
        model.operations.removeAll()
        model.focusedWindows.removeAll()
        settle()
        if !marked() { failures.append("polling did not detect a Space move without an AX notification") }
        controller.session.realign()
        controller.session.refitDisplacedWindows()
        controller.session.raiseSelected(activate: true)
        if model.operations.contains(.move(1)) || model.operations.contains(.resize(1))
            || model.operations.contains(.raise(1)) || model.windows[1].frame != elsewhere {
            failures.append("a window on another Space was aligned, returned or raised")
        }
        if model.focusedWindows.contains(1) {
            failures.append("workspace activation focused a window on another Space")
        }
        if controller.session.alignedFrame(for: remoteID) != nil {
            failures.append("another-Space window retained its pane coverage frame")
        }
        if !marked() { failures.append("another-Space tab has no status indicator tooltip") }
        if let chrome = controller.window.contentView as? WorkspaceChromeView {
            chrome.showsTabIconsOnly = true
            if !marked() { failures.append("icon-only tabs hid the other-Space indicator") }
            chrome.showsTabIconsOnly = false
            controller.session.setTabPinned(true, for: remoteID)
            if !marked() { failures.append("pinning a tab hid its other-Space indicator") }
            controller.session.setTabPinned(false, for: remoteID)
        }
        let selected = controller.session.selectedID
        controller.session.observeFocusedWindow(model.windows[1].element)
        if controller.session.selectedID != selected {
            failures.append("focusing a window on another Space changed the workspace's selection")
        }
        model.windows[1].minimized = true
        controller.session.refitDisplacedWindows()
        controller.session.resume()
        if !model.windows[1].minimized {
            failures.append("a minimized window on another Space was restored")
        }
        model.windows[1].minimized = false

        queryFails = true
        model.operations.removeAll()
        settle()
        controller.session.realign()
        if model.operations.contains(.move(1)) || model.operations.contains(.resize(1)) || !marked() {
            failures.append("a failed Space query forgot a window's known other-Space placement")
        }
        queryFails = false
        secondSpaces = []
        firstSpaces = [1]
        settle()
        model.operations.removeAll()
        controller.session.refitDisplacedWindows()
        if model.operations.contains(.move(1)) || model.operations.contains(.resize(1)) || !marked() {
            failures.append("unknown Space membership resumed a known other-Space window")
        }
        secondSpaces = [2]
        controller.managedWindowMoveAction = .follow
        settle(1.6)
        let workspaceFrame = controller.window.frame
        model.windows[1].frame.origin.x += 70
        controller.windowsChangedOutsideWorkspace(model.windows[1].element, mouseButtonDown: false)
        settle()
        if controller.window.frame != workspaceFrame {
            failures.append("the workspace followed a window moving on another Space")
        }
        let remote = WindowServerWindow(
            id: 1002, processID: ProcessInfo.processInfo.processIdentifier, frame: model.windows[1].frame
        )
        if controller.beginManagedWindowDrag(windowServerWindow: remote) {
            failures.append("a window on another Space became the follow leader")
            controller.finishManagedWindowDrag()
        }
        controller.session.beginLiveFollowMove(excluding: localID)
        let follow = controller.session.followMove(by: CGVector(dx: 20, dy: 10), excluding: localID)
        if follow.requests.contains(where: { $0.managedID == remoteID }) {
            failures.append("live following queued a write to another Space")
        }
        controller.session.endLiveFollowMove()
        secondSpaces = [1]
        controller.windowsChangedOutsideWorkspace(model.windows[1].element, mouseButtonDown: false)
        let returnDeadline = Date().addingTimeInterval(2)
        while Date() < returnDeadline,
              marked() || controller.session.alignedFrame(for: remoteID) != model.windows[1].frame {
            settle(0.02)
        }
        if marked() || controller.session.alignedFrame(for: remoteID) != model.windows[1].frame {
            failures.append("returning to the workspace's Space did not resume fitting and clear the marker")
        }
        let drag = WindowServerWindow(
            id: 1002, processID: ProcessInfo.processInfo.processIdentifier, frame: model.windows[1].frame
        )
        if !controller.beginManagedWindowDrag(windowServerWindow: drag) {
            failures.append("the returned window could not become a follow leader")
        }
        let beforeSpaceMove = controller.window.frame
        let beforePeerSpaceMove = model.windows[0].frame
        let movedLeaderFrame = drag.frame.offsetBy(dx: 80, dy: 40)
        model.windows[1].frame = movedLeaderFrame
        controller.updateManagedWindowDrag(using: WindowServerWindow(
            id: 1002, processID: ProcessInfo.processInfo.processIdentifier, frame: movedLeaderFrame
        ), mouseButtonDown: true)
        _ = controller.liveWindowMover.waitUntilIdle(timeout: 1)
        settle(0.1)
        if controller.window.frame == beforeSpaceMove || model.windows[0].frame == beforePeerSpaceMove {
            failures.append("the fixture did not move the workspace and peer before the Space transfer")
        }
        secondSpaces = [2]
        controller.refreshWindowSpaces()
        controller.finishManagedWindowDrag()
        _ = controller.liveWindowMover.waitUntilIdle(timeout: 1)
        settle(0.1)
        if controller.isTrackingManagedWindowDrag || controller.window.frame != beforeSpaceMove
            || model.windows[0].frame != beforePeerSpaceMove {
            failures.append("a Space move did not return the workspace and peer windows to their pre-drag positions")
        }
        if model.windows[1].frame != movedLeaderFrame {
            failures.append("rollback changed the window that moved to another Space")
        }
        if controller.session.combineVisiblePanes() == nil || !marked() {
            failures.append("a combined tab did not mark its member on another Space")
        }
        shownSpaces = [1, 2]
        controller.refreshWindowSpaces()
        settle()
        if marked() || controller.session.alignedFrame(for: remoteID) != model.windows[1].frame {
            failures.append("another display's visible desktop was treated as an unavailable Space")
        }
        // The desktop switch hides the workspace's desktop before the carried window lands on the shown one, and its
        // app is too busy to report the window's frame at the release.
        shownSpaces = [1]
        secondSpaces = [1]
        controller.refreshWindowSpaces()
        settle()
        let busyDrag = WindowServerWindow(
            id: 1002, processID: ProcessInfo.processInfo.processIdentifier, frame: model.windows[1].frame
        )
        if !controller.beginManagedWindowDrag(windowServerWindow: busyDrag) {
            failures.append("the window could not become a follow leader before a busy Space transfer")
        }
        let beforeBusyMove = controller.window.frame
        let beforeBusyPeer = model.windows[0].frame
        let busyLeaderFrame = busyDrag.frame.offsetBy(dx: 60, dy: 30)
        model.windows[1].frame = busyLeaderFrame
        controller.updateManagedWindowDrag(using: WindowServerWindow(
            id: 1002, processID: ProcessInfo.processInfo.processIdentifier, frame: busyLeaderFrame
        ), mouseButtonDown: true)
        _ = controller.liveWindowMover.waitUntilIdle(timeout: 1)
        settle(0.1)
        secondSpaces = []
        shownSpaces = [2]
        model.busyWindows.insert(1)
        controller.finishManagedWindowDrag()
        _ = controller.liveWindowMover.waitUntilIdle(timeout: 1)
        settle(0.1)
        let busyNotice = (controller.window.contentView as? WorkspaceChromeView)?.currentNoticeText
        model.busyWindows.remove(1)
        settle()
        if controller.isTrackingManagedWindowDrag || controller.window.frame != beforeBusyMove
            || model.windows[0].frame != beforeBusyPeer {
            failures.append(
                "releasing a window carried to the shown desktop left the workspace or peer moved: "
                    + "\(controller.window.frame) vs \(beforeBusyMove), \(model.windows[0].frame) vs \(beforeBusyPeer)"
            )
        }
        if busyNotice == L("管理ウィンドウの位置を取得できませんでした。ペインに戻します。")
            || model.windows[1].frame != busyLeaderFrame {
            failures.append("a window carried to the shown desktop was put back into its pane")
        }
        secondSpaces = [2]
        controller.refreshWindowSpaces()
        if !marked() {
            failures.append("a window that landed on the shown desktop was not marked as being on another Space")
        }
        let other = WindowSession(access: client)
        if !controller.session.transferWindow(remoteID, to: other, cell: 0) || other.cells.contains(remoteID) {
            failures.append("a tab on another desktop was put into a pane of the workspace it moved to")
        }
        if !other.transferWindow(remoteID, to: controller.session) || controller.session.cells.contains(remoteID) {
            failures.append("a tab on another desktop moved back to its workspace was put into a pane")
        }

        let button = WorkspaceTabButton(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        button.showsOtherSpaceIndicator = true
        button.showsAudioIndicator = true
        button.hasPinBadge = true
        button.shortcutNumber = 2
        if let space = button.otherSpaceIndicator, let audio = button.audioIndicator,
           let number = button.shortcutNumberBadge {
            if space.frame.intersects(audio.frame) || space.frame.intersects(number.frame) {
                failures.append("the other-Space indicator overlaps the speaker or shortcut badge")
            }
        } else {
            failures.append("the other-Space indicator displaced a speaker or shortcut badge on a wide tab")
        }
        button.setFrameSize(NSSize(width: WindowGeometry.minimumTabContentWidth, height: 24))
        if button.otherSpaceIndicator?.isHidden != false
            || button.otherSpaceIndicator.map({ button.bounds.contains($0.frame) }) != true {
            failures.append("a crowded, pane-pinned tab lost its other-Space indicator")
        }
        controller.quitting = true
        let queriesBeforeClosing = spaceQueries
        controller.windowsChangedOutsideWorkspace(model.windows[0].element, mouseButtonDown: false)
        controller.windowRestoredOutsideWorkspace(model.windows[0].element)
        controller.session.refreshSpacePlacement(force: true)
        if spaceQueries != queriesBeforeClosing {
            failures.append("a closing workspace still queried its windows' Space membership")
        }
        return failures
    }

    /// Puts a real helper window on a desktop that isn't shown, where Accessibility leaves it out of the app's window
    /// list, then checks that a scan (as when restoring saved tabs) still offers it, and that adding it marks it
    /// without moving it. Needs a second desktop on the main display; nothing is shown on it.
    static func runOtherSpaceScanChecks(cycleTabs: Bool = false) -> [String] {
        guard WindowAccess.isTrusted else { return ["the other-Space scan check needs Accessibility permission"] }
        guard let elsewhere = SpaceTransferSmoke.desktopNotShown() else {
            return ["the other-Space scan check needs a second desktop"]
        }
        let helper: ActivationHelperProcess
        switch ActivationHelperProcess.launch(resizable: true) {
        case .success(let launched): helper = launched
        case .failure(let failure): return [failure.message]
        }
        defer { helper.terminate() }
        guard let application = NSRunningApplication(processIdentifier: helper.pid) else {
            return ["the other-Space scan helper exited"]
        }
        let numbers = helper.windows.map { CGWindowID($0) }
        let remote = numbers[1]
        func wait(_ seconds: TimeInterval, until condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
            return condition()
        }
        func listed() -> Set<CGWindowID> {
            Set(WindowAccess.windowElements(application)?.compactMap(WindowAccess.windowID(of:)) ?? [])
        }
        func spaces() -> Set<UInt64>? { try? WindowAccess.spaceSnapshot(for: [remote]).windows[remote] }
        func frame() -> CGRect? { try? WindowAccess.windowServerWindows(withIDs: [remote]).first?.frame }
        guard wait(3, until: { listed().isSuperset(of: numbers) }) else {
            return ["the other-Space scan helper windows never appeared to Accessibility"]
        }
        helper.send("space 1 \(elsewhere)")
        guard wait(3, until: { spaces() == [elsewhere] && !listed().contains(remote) }) else {
            return ["the helper window did not leave the shown desktop and its app's Accessibility window list"]
        }
        let scan = WindowAccess.scan()
        let found = scan.windows.filter { $0.application.processIdentifier == helper.pid }
        let foundNumbers = found.compactMap { WindowAccess.windowID(of: $0.element) }
        var failures: [String] = []
        if foundNumbers.sorted() != numbers.sorted() {
            failures.append("a scan lost a window on another desktop or listed one twice: "
                + "\(foundNumbers) of \(numbers)")
        }
        if scan.failedApplications.contains(application.localizedName ?? "App") {
            failures.append("a scan reported the app with a window on another desktop as unreadable")
        }
        guard let candidate = found.first(where: { WindowAccess.windowID(of: $0.element) == remote }) else {
            return failures
        }
        let controller = WorkspaceController(name: "Other Space scan")
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        controller.window.orderFrontRegardless()
        // Restoring adds windows to a workspace already showing its restore page, so its desktop is known.
        let workspaceNumber = CGWindowID(controller.window.windowNumber)
        guard wait(2, until: {
            (try? WindowAccess.spaceSnapshot(for: [workspaceNumber]).windows[workspaceNumber]?.isEmpty) == false
        }) else {
            failures.append("the workspace window never appeared on a desktop")
            return failures
        }
        let frameBefore = frame()
        controller.session.add([candidate])
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        if !controller.session.windows.contains(where: {
            $0.candidate.isSameWindow(as: candidate) && controller.session.windowsOnOtherSpaces.contains($0.id)
        }) {
            failures.append("a window added from another desktop was not marked as being there")
        }
        let spacesAfterAdd = spaces()
        let frameAfterAdd = frame()
        if spacesAfterAdd != [elsewhere] || frameAfterAdd != frameBefore {
            failures.append(
                "adding a window on another desktop moved it: spaces \(String(describing: spacesAfterAdd)), "
                    + "frame \(String(describing: frameBefore)) -> \(String(describing: frameAfterAdd))"
            )
        }
        if cycleTabs {
            guard let local = found.first(where: { WindowAccess.windowID(of: $0.element) == numbers[0] }) else {
                return failures + ["missing local tab for cross-desktop cycling"]
            }
            controller.spaceGroup.makeWorkspace = { WorkspaceController(name: "Tab cycle member") }
            controller.session.add(local)
            func isFocused(_ number: CGWindowID) -> Bool {
                NSWorkspace.shared.frontmostApplication == application
                    && WindowAccess.focusedWindow(application).flatMap(WindowAccess.windowID(of:)) == number
            }
            defer {
                if !controller.window.isOnActiveSpace { controller.window.makeKeyAndOrderFront(nil) }
            }
            controller.cycleTabs(1)
            guard wait(5, until: {
                controller.refreshWindowSpaces()
                return controller.spaceGroup.members[elsewhere]?.window.isOnActiveSpace == true && isFocused(remote)
            }), let destination = controller.spaceGroup.members[elsewhere] else {
                return failures + ["next tab did not switch desktops and focus the remote helper window"]
            }
            destination.cycleTabs(-1)
            if !wait(5, until: { controller.window.isOnActiveSpace && isFocused(numbers[0]) }) {
                failures.append("previous tab did not return to the original desktop and focus its helper window")
            }
            return failures
        }
        // A workspace standing in on another desktop is placed there before it is ever shown.
        let member = WorkspaceController(name: "Other Space scan member")
        defer { member.finishClosing() }
        do {
            try WindowAccess.moveWindowToSpace(member.window, spaceID: elsewhere)
        } catch {
            failures.append("a workspace could not be placed on a hidden desktop: \(error)")
        }
        return failures
    }

    /// A desktop the workspace's windows were moved to gets a workspace of its own when shown, sharing the tabs while
    /// its panes show the windows there; it closes once that desktop holds none of them.
    static func runSpaceWorkspaceGroupChecks() -> [String] {
        let model = Model(windowCount: 3)
        var client = access(for: model)
        var windowSpaces: [Int: Set<UInt64>] = [0: [1], 1: [1], 2: [1]]
        var workspaceSpaces: [CGWindowID: Set<UInt64>] = [:]
        var shown: Set<UInt64> = [1]
        var workspaces: [WorkspaceController] = []
        var unreadable: Set<Int> = []
        client.windowID = { element in
            (try? model.index(of: element)).flatMap { unreadable.contains($0) ? nil : CGWindowID($0 + 1001) }
        }
        client.spaceSnapshot = { ids in
            let numbers = Set(workspaces.map { CGWindowID(max($0.window.windowNumber, 0)) })
            return WindowSpaceSnapshot(
                windows: Dictionary(ids.map { id -> (CGWindowID, Set<UInt64>) in
                    numbers.contains(id) ? (id, workspaceSpaces[id] ?? [1]) : (id, windowSpaces[Int(id) - 1001] ?? [])
                }, uniquingKeysWith: { first, _ in first }),
                shown: shown, shownFullScreenSpaces: shown.intersection([4])
            )
        }
        let primary = WorkspaceController(name: "Space group", access: client)
        workspaces.append(primary)
        let group = primary.spaceGroup
        group.windowServerWindows = {
            model.windows.enumerated().map { index, window in
                WindowServerWindow(
                    id: CGWindowID(index + 1001), processID: ProcessInfo.processInfo.processIdentifier,
                    frame: window.frame, layer: 0
                )
            }
        }
        group.moveToSpace = { window, space in workspaceSpaces[CGWindowID(window.windowNumber)] = [space] }
        var reenterDuringWorkspaceCreation = false
        group.makeWorkspace = {
            let member = WorkspaceController(name: "Space group", access: client)
            member.join(group)
            workspaces.append(member)
            if reenterDuringWorkspaceCreation {
                reenterDuringWorkspaceCreation = false
                primary.refreshWindowSpaces()
            }
            return member
        }
        defer {
            for workspace in workspaces {
                workspace.quitting = true
                workspace.window.orderOut(nil)
            }
        }
        primary.window.orderFrontRegardless()
        primary.session.add(model.windows.map {
            WindowCandidate(element: $0.element, application: .current, title: "Space group")
        })
        primary.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        let ids = primary.session.windows.map(\.id)
        guard ids.count == 3 else { return ["the space group fixture could not add its windows"] }
        var failures: [String] = []

        // A media viewer can occupy a full-screen Space without setting AXFullScreen on its window.
        let mediaFrame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        windowSpaces[2] = [4]
        model.windows[2].frame = mediaFrame
        shown = [1, 4]
        primary.refreshWindowSpaces()
        primary.session.realign()
        if model.windows[2].frame != mediaFrame {
            failures.append("a full-screen media window on a second display was pulled back into its pane")
        }
        shown = [4]
        primary.refreshWindowSpaces()
        if group.members[4] != nil {
            failures.append("a workspace opened over full-screen media")
        }
        windowSpaces[2] = [1]
        shown = [1]
        primary.refreshWindowSpaces()
        let returnDeadline = Date().addingTimeInterval(2)
        while model.windows[2].frame == mediaFrame, Date() < returnDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        if primary.session.windowsOnOtherSpaces.contains(ids[2]) || model.windows[2].frame == mediaFrame
            || primary.session.alignedFrame(for: ids[2]) != model.windows[2].frame {
            failures.append("a window did not rejoin its workspace after leaving media full screen")
        }

        windowSpaces[2] = [2]
        shown = [2]
        reenterDuringWorkspaceCreation = true
        primary.refreshWindowSpaces()
        if workspaces.count != group.workspaces.count {
            failures.append("re-entering a Space refresh while opening a workspace left an untracked duplicate")
        }
        group.closeMembers()
        for workspace in workspaces where workspace !== primary && !workspace.quitting {
            workspace.finishClosing()
        }
        workspaces.removeAll { $0 !== primary }
        windowSpaces = [0: [1], 1: [1], 2: [1]]
        shown = [1]
        primary.refreshWindowSpaces()

        windowSpaces[2] = [2]
        shown = [2]
        primary.refreshWindowSpaces()
        guard let member = group.members[2] else {
            return ["showing a desktop holding a workspace's window did not open a workspace there"]
        }
        if !member.isSpaceMember || !member.window.isVisible
            || workspaceSpaces[CGWindowID(member.window.windowNumber)] != [2] {
            failures.append("the workspace for another desktop was not shown on that desktop")
        }
        if member.session.tabIDs != primary.session.tabIDs || member.session.windows.map(\.id) != ids {
            failures.append("the workspace on another desktop did not share the tabs")
        }
        if member.session.cells.compactMap({ $0 }) != [ids[2]] {
            failures.append("the workspace on another desktop did not show only its desktop's window in its pane: "
                + "\(member.session.cells)")
        }
        if member.session.alignedFrame(for: ids[2]) != model.windows[2].frame {
            failures.append("the window on another desktop was not fitted into that desktop's workspace")
        }
        if member.session.windowsOnOtherSpaces != [ids[0], ids[1]]
            || !primary.session.windowsOnOtherSpaces.contains(ids[2]) || primary.session.cells.contains(ids[2]) {
            failures.append("the workspaces did not mark each other's windows as on another desktop")
        }

        // Both workspaces hold the pressed window; the original one, listed first, can't follow it on this desktop.
        primary.managedWindowMoveAction = .follow
        member.managedWindowMoveAction = .follow
        let processID = ProcessInfo.processInfo.processIdentifier
        func memberWindowSample() -> WindowServerWindow {
            WindowServerWindow(id: 1003, processID: processID, frame: model.windows[2].frame)
        }
        var press = ManagedWindowPress()
        press.windowReceivingClick = { _, _ in 1003 }
        press.windows = { [memberWindowSample()] }
        let memberStart = member.window.frame
        let primaryStart = primary.window.frame
        press.begin(
            at: NSPoint(x: memberStart.midX, y: memberStart.midY), reachedWindowDock: false,
            controllers: group.workspaces
        )
        if !member.isTrackingManagedWindowDrag || primary.isTrackingManagedWindowDrag {
            failures.append("pressing a window on another desktop did not follow it with that desktop's workspace")
        } else {
            model.windows[2].frame.origin.x += 40
            model.windows[2].frame.origin.y += 20
            member.updateManagedWindowDrag(using: [memberWindowSample()], mouseButtonDown: true)
            let delta = CGPoint(
                x: member.window.frame.minX - memberStart.minX, y: member.window.frame.minY - memberStart.minY
            )
            if abs(delta.x - 40) > 1 || abs(delta.y + 20) > 1 || primary.window.frame != primaryStart {
                failures.append("the workspace on another desktop did not follow its dragged window live: \(delta)")
            }
        }
        member.finishManagedWindowDrag()
        primary.finishManagedWindowDrag()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))

        let primaryCells = primary.session.cells
        let memberCells = member.session.cells
        model.focusedWindows.removeAll()
        primary.session.select(ids[2], activate: true)
        if !model.focusedWindows.contains(2) || primary.session.cells != primaryCells
            || member.session.selectedID != ids[2] {
            failures.append("selecting a tab on another desktop did not show it in that desktop's workspace")
        }
        model.focusedWindows.removeAll()
        member.session.select(ids[0], activate: true)
        if !model.focusedWindows.contains(0) || member.session.cells != memberCells
            || primary.session.selectedID != ids[0] {
            failures.append("selecting a tab from another desktop did not show it in the original workspace")
        }
        model.focusedWindows.removeAll()
        primary.cycleTabs(-1)
        member.cycleTabs(1)
        if model.focusedWindows != [2, 0] || primary.session.selectedID != ids[0] || member.session
            .cells != memberCells {
            failures.append("previous and next did not wrap across desktops in shared tab order")
        }

        primary.session.remove(ids[1], closeWindow: false)
        let restored = model.windows[1].frame
        model.operations.removeAll()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        member.session.realign()
        if member.session.managedByID[ids[1]] != nil || member.session.tabIDs != primary.session.tabIDs {
            failures.append("releasing a tab did not remove it from the workspace on another desktop")
        }
        if model.windows[1].frame != restored
            || model.operations.contains(where: { [.move(1), .resize(1)].contains($0) }) {
            failures.append("the workspace on another desktop moved a window released elsewhere")
        }
        member.session.add([WindowCandidate(element: model.windows[1].element, application: .current, title: "Back")])
        if member.session.tabIDs != primary.session.tabIDs || primary.session.windows.count != 3 {
            failures.append("a tab added on another desktop was not shared with the original workspace")
        }
        if member.session.cells.compactMap({ $0 }) != [ids[2]] {
            failures.append("a tab added on another desktop replaced the pane showing that desktop's window")
        }

        windowSpaces[0] = [3]
        primary.refreshWindowSpaces()
        model.operations.removeAll()
        primary.session.realign()
        if !primary.session.windowsOnOtherSpaces.contains(ids[0]) || primary.session.alignedFrame(for: ids[0]) != nil
            || model.operations.contains(where: { [.move(0), .resize(0)].contains($0) }) {
            failures.append("a window that left the original workspace's desktop was still fitted into its pane")
        }
        if group.members[3] != nil {
            failures.append("a workspace was opened on a desktop that isn't shown")
        }
        shown = [3]
        primary.refreshWindowSpaces()
        if let third = group.members[3] {
            if third.session.cells.compactMap({ $0 }) != [ids[0]] || third.session.tabIDs != primary.session.tabIDs {
                failures.append("the workspace on a third desktop did not show its desktop's window")
            }
        } else {
            failures.append("showing a third desktop holding a window did not open a workspace there")
        }

        let opened = group.members.values.map { $0 }
        windowSpaces = [0: [1], 1: [1], 2: [1]]
        shown = [1]
        primary.refreshWindowSpaces()
        if !group.members.isEmpty || !opened.allSatisfy(\.quitting) || opened.contains(where: \.window.isVisible) {
            failures.append("a workspace on a desktop left without the windows did not close")
        }
        if primary.session.sharesTabsAcrossDesktops {
            failures.append("the original workspace still shared its tabs after the others closed")
        }
        if primary.session.windows.count != 3 || !primary.session.windowsOnOtherSpaces.isEmpty
            || !primary.window.isVisible {
            failures.append("closing the workspaces on other desktops lost the original workspace's windows")
        }
        // A window whose number can't be read is on an unknown desktop, not one without the workspace.
        unreadable = [0, 1]
        windowSpaces[2] = [2]
        primary.refreshWindowSpaces()
        unreadable = [0, 1, 2]
        primary.refreshWindowSpaces()
        unreadable = []
        if !primary.window.isVisible {
            failures.append("the original workspace hid while its windows' desktops couldn't be read")
        }
        if let unknown = group.members[2] {
            failures.append("a workspace was opened while the original workspace's desktop was shown")
            unknown.finishClosing()
        }
        windowSpaces[2] = [1]
        primary.refreshWindowSpaces()

        windowSpaces[2] = [2]
        shown = [2]
        primary.refreshWindowSpaces()
        if let drifted = group.members[2] {
            workspaceSpaces[CGWindowID(drifted.window.windowNumber)] = [1]
            primary.refreshWindowSpaces()
            if !drifted.quitting {
                failures.append("a workspace moved onto the original workspace's desktop did not close")
            }
        } else {
            failures.append("showing a desktop again did not open a workspace there")
        }
        return failures
    }

    static func runManagedWindowFollowChecks() -> [String] {
        let model = Model(windowCount: 2)
        var client = access(for: model)
        client.windowID = { element in
            model.windows.firstIndex { CFEqual($0.element, element) }.map { CGWindowID($0 + 1) }
        }
        let controller = WorkspaceController(name: "Window follow \(UUID())", access: client)
        var liveFollowSampleCalls = 0
        controller.managedWindowMoveAction = .follow
        controller.liveFollowWindowServerSamples = { ids in
            liveFollowSampleCalls += 1
            return model.windows.enumerated().compactMap { index, window in
                guard ids.contains(CGWindowID(index + 1)) else { return nil }
                return WindowServerWindow(
                    id: CGWindowID(index + 1), processID: ProcessInfo.processInfo.processIdentifier,
                    frame: window.frame, layer: 0
                )
            }
        }
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        let candidates = model.windows.map {
            WindowCandidate(element: $0.element, application: .current, title: "Follow")
        }
        controller.session.add(candidates)
        controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        controller.window.orderFrontRegardless()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        model.operations.removeAll()
        // Resizes and zooms are applied once the frames settle after the release.
        func settleAfterRelease(until condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(1.5)
            while !condition(), Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
        }

        let processID = ProcessInfo.processInfo.processIdentifier
        let initialWindow = WindowServerWindow(id: 1, processID: processID, frame: model.windows[0].frame)
        guard model.windows.count == 2, controller.session.windows.count == 2,
              controller.beginManagedWindowDrag(windowServerWindow: initialWindow)
        else { return ["managed-window follow fixture could not capture its leader"] }
        let leaderStart = model.windows[0].frame
        let peerStart = model.windows[1].frame
        let workspaceStart = controller.window.frame
        let selected = controller.session.selectedID
        let cells = controller.session.cells
        var failures: [String] = []
        model.windows[0].frame.origin.x += 60
        model.windows[0].frame.origin.y += 30
        let firstSample = WindowServerWindow(id: 1, processID: processID, frame: model.windows[0].frame)
        controller.updateManagedWindowDrag(using: [firstSample], mouseButtonDown: true)
        _ = controller.liveWindowMover.waitUntilIdle(timeout: 1)
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        let firstWorkspaceDelta = CGPoint(
            x: controller.window.frame.minX - workspaceStart.minX,
            y: controller.window.frame.minY - workspaceStart.minY
        )
        let firstPeerDelta = CGPoint(
            x: model.windows[1].frame.minX - peerStart.minX,
            y: model.windows[1].frame.minY - peerStart.minY
        )
        if abs(firstWorkspaceDelta.x - 60) > 1 || abs(firstWorkspaceDelta.y + 30) > 1 {
            failures.append("the workspace did not follow while the leader was still moving: \(firstWorkspaceDelta)")
        }
        if abs(firstPeerDelta.x - 60) > 1 || abs(firstPeerDelta.y - 30) > 1 {
            failures.append("the other pane did not follow during the drag: \(firstPeerDelta)")
        }

        model.windows[0].frame.origin.x += 30
        model.windows[0].frame.origin.y += 15
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        let lastSample = WindowServerWindow(id: 1, processID: processID, frame: model.windows[0].frame)
        controller.updateManagedWindowDrag(using: [lastSample], mouseButtonDown: true)
        let lastWorkspaceDelta = CGPoint(
            x: controller.window.frame.minX - workspaceStart.minX,
            y: controller.window.frame.minY - workspaceStart.minY
        )
        if abs(lastWorkspaceDelta.x - 90) > 1 || abs(lastWorkspaceDelta.y + 45) > 1 {
            failures.append("a later drag sample did not update the live workspace offset: \(lastWorkspaceDelta)")
        }
        if liveFollowSampleCalls != 1 {
            failures.append("live-follow coverage sampled WindowServer \(liveFollowSampleCalls) times in one drag")
        }
        controller.finishManagedWindowDrag()

        let leaderDelta = CGPoint(
            x: model.windows[0].frame.minX - leaderStart.minX,
            y: model.windows[0].frame.minY - leaderStart.minY
        )
        let peerDelta = CGPoint(
            x: model.windows[1].frame.minX - peerStart.minX,
            y: model.windows[1].frame.minY - peerStart.minY
        )
        let workspaceDelta = CGPoint(
            x: controller.window.frame.minX - workspaceStart.minX,
            y: controller.window.frame.minY - workspaceStart.minY
        )
        if abs(leaderDelta.x - 90) > 1 || abs(leaderDelta.y - 45) > 1 {
            failures.append("following changed the leader window's drag: \(leaderDelta)")
        }
        if abs(peerDelta.x - 90) > 1 || abs(peerDelta.y - 45) > 1 {
            failures.append("the other pane did not follow the leader: \(peerDelta)")
        }
        if abs(workspaceDelta.x - 90) > 1 || abs(workspaceDelta.y + 45) > 1 {
            failures.append("the workspace did not follow the leader in screen coordinates: \(workspaceDelta)")
        }
        if controller.session.selectedID != selected || controller.session.cells != cells {
            failures.append("following changed the selected tab or pane assignments")
        }
        if model.operations.contains(where: {
            if case .raise = $0 { return true }
            return false
        }) {
            failures.append("following raised managed windows over the foreground app")
        }

        let stableWorkspace = controller.window.frame
        let fittedLeaderSize = model.windows[0].frame.size
        let resizeStart = WindowServerWindow(id: 1, processID: processID, frame: model.windows[0].frame)
        guard controller.beginManagedWindowDrag(windowServerWindow: resizeStart) else {
            return failures + ["managed-window resize fixture could not capture its leader"]
        }
        model.windows[0].frame.origin.x -= 25
        model.windows[0].frame.size.width += 50
        let resizeSample = WindowServerWindow(id: 1, processID: processID, frame: model.windows[0].frame)
        controller.updateManagedWindowDrag(using: [resizeSample], mouseButtonDown: true)
        if controller.window.frame != stableWorkspace {
            failures.append("resizing a managed window moved its workspace")
        }
        controller.finishManagedWindowDrag()
        settleAfterRelease { model.windows[0].frame.size == fittedLeaderSize }
        if model.windows[0].frame.size != fittedLeaderSize {
            failures.append("a resized managed window was not returned to its pane")
        }

        let leaderID = controller.session.windows[0].id
        let originalPaneWidth = controller.session.alignedFrame(for: leaderID)?.width ?? 0
        let dividerStart = WindowServerWindow(id: 1, processID: processID, frame: model.windows[0].frame)
        guard controller.beginManagedWindowDrag(windowServerWindow: dividerStart) else {
            return failures + ["managed-window divider fixture could not capture its leader"]
        }
        model.windows[0].frame.size.width += 80
        controller.finishManagedWindowDrag()
        settleAfterRelease { (controller.session.alignedFrame(for: leaderID)?.width ?? 0) > originalPaneWidth + 20 }
        let resizedPaneWidth = controller.session.alignedFrame(for: leaderID)?.width ?? 0
        if resizedPaneWidth <= originalPaneWidth + 20 || controller.session.customLayout != nil {
            failures.append(
                "resizing an inner grid edge did not update its regular-grid track: "
                    + "\(originalPaneWidth) -> \(resizedPaneWidth), custom \(controller.session.customLayout != nil)"
            )
        }

        controller.session.setGrid(WorkspaceGridSize(columns: 1, rows: 2))
        controller.session.realign(raiseWindows: false)
        let verticalPaneHeight = controller.session.alignedFrame(for: leaderID)?.height ?? 0
        guard let verticalPaneIndex = controller.session.cells.firstIndex(of: leaderID) else {
            return failures + ["managed-window vertical-divider fixture could not find its pane"]
        }
        let verticalEdge: WorkspaceResizeEdges = verticalPaneIndex == 0 ? .bottom : .top
        let verticalDividerStart = WindowServerWindow(id: 1, processID: processID, frame: model.windows[0].frame)
        guard controller.beginManagedWindowDrag(windowServerWindow: verticalDividerStart) else {
            return failures + ["managed-window vertical-divider fixture could not capture its leader"]
        }
        if verticalEdge == .bottom {
            model.windows[0].frame.size.height += 60
        } else {
            model.windows[0].frame.origin.y -= 60
            model.windows[0].frame.size.height += 60
        }
        controller.finishManagedWindowDrag()
        settleAfterRelease {
            (controller.session.alignedFrame(for: leaderID)?.height ?? 0) > verticalPaneHeight + 20
        }
        let resizedVerticalPaneHeight = controller.session.alignedFrame(for: leaderID)?.height ?? 0
        if resizedVerticalPaneHeight <= verticalPaneHeight + 20 {
            failures.append("resizing an inner vertical edge did not update its regular-grid track")
        }

        controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        controller.session.realign(raiseWindows: false)
        controller.session.setCustomLayout(PaneLayout.grid(columnWeights: [1, 1], rowWeights: [1]))
        controller.session.realign(raiseWindows: false)
        let customPaneWidth = controller.session.alignedFrame(for: leaderID)?.width ?? 0
        guard let customPaneIndex = controller.session.cells.firstIndex(of: leaderID) else {
            return failures + ["managed-window custom-divider fixture could not find its pane"]
        }
        let customDividerStart = WindowServerWindow(id: 1, processID: processID, frame: model.windows[0].frame)
        guard controller.beginManagedWindowDrag(windowServerWindow: customDividerStart) else {
            return failures + ["managed-window custom-divider fixture could not capture its leader"]
        }
        if customPaneIndex == 0 {
            model.windows[0].frame.size.width += 60
        } else {
            model.windows[0].frame.origin.x += 60
            model.windows[0].frame.size.width -= 60
        }
        controller.finishManagedWindowDrag()
        settleAfterRelease {
            abs((controller.session.alignedFrame(for: leaderID)?.width ?? 0) - customPaneWidth) > 20
        }
        let resizedCustomPaneWidth = controller.session.alignedFrame(for: leaderID)?.width ?? 0
        if controller.session.customLayout == nil
            || (customPaneIndex == 0 && resizedCustomPaneWidth <= customPaneWidth + 20)
            || (customPaneIndex != 0 && resizedCustomPaneWidth >= customPaneWidth - 20)
        {
            failures.append("resizing an inner custom-layout edge did not update its adjacent divider")
        }

        let alignedFrames = controller.session.cells.compactMap { id in
            id.flatMap { controller.session.alignedFrame(for: $0) }
        }
        guard let leaderPane = controller.session.alignedFrame(for: leaderID),
              let contentMinX = alignedFrames.map(\.minX).min(),
              let contentMaxX = alignedFrames.map(\.maxX).max()
        else { return failures + ["managed-window workspace-edge fixture could not read pane frames"] }
        let outerEdge: WorkspaceResizeEdges
        if abs(leaderPane.minX - contentMinX) <= 1 {
            outerEdge = .left
        } else if abs(leaderPane.maxX - contentMaxX) <= 1 {
            outerEdge = .right
        } else {
            return failures + ["managed-window workspace-edge fixture did not find an outer pane edge"]
        }
        let workspaceBeforeOuterResize = controller.window.frame
        let outerResizeStart = WindowServerWindow(id: 1, processID: processID, frame: model.windows[0].frame)
        guard controller.beginManagedWindowDrag(windowServerWindow: outerResizeStart) else {
            return failures + ["managed-window workspace-edge fixture could not capture its leader"]
        }
        if outerEdge == .left {
            model.windows[0].frame.origin.x -= 50
        }
        model.windows[0].frame.size.width += 50
        controller.finishManagedWindowDrag()
        settleAfterRelease { controller.window.frame.width > workspaceBeforeOuterResize.width + 40 }
        let expectedWorkspaceFrame = outerEdge == .left
            ? CGRect(
                x: workspaceBeforeOuterResize.minX - 50,
                y: workspaceBeforeOuterResize.minY,
                width: workspaceBeforeOuterResize.width + 50,
                height: workspaceBeforeOuterResize.height
            )
            : CGRect(
                x: workspaceBeforeOuterResize.minX,
                y: workspaceBeforeOuterResize.minY,
                width: workspaceBeforeOuterResize.width + 50,
                height: workspaceBeforeOuterResize.height
            )
        if !WindowGeometry.fits(controller.window.frame, requested: expectedWorkspaceFrame, tolerance: 1)
        {
            failures.append(
                "resizing an outer managed-window edge did not resize the workspace: "
                    + "\(workspaceBeforeOuterResize) -> \(controller.window.frame)"
            )
        }

        guard let screen = controller.window.screen, let primaryScreen = NSScreen.screens.first else {
            return failures + ["managed-window maximize fixture could not find its screen"]
        }
        let maximizeStart = WindowServerWindow(id: 1, processID: processID, frame: model.windows[0].frame)
        guard controller.beginManagedWindowDrag(windowServerWindow: maximizeStart) else {
            return failures + ["managed-window maximize fixture could not capture its leader"]
        }
        model.windows[0].frame = WindowGeometry.accessibilityRect(
            from: screen.visibleFrame, primaryScreenTop: primaryScreen.frame.maxY
        )
        controller.finishManagedWindowDrag()
        settleAfterRelease { WindowGeometry.fits(controller.window.frame, requested: screen.visibleFrame, tolerance: 1)
        }
        if !WindowGeometry.fits(controller.window.frame, requested: screen.visibleFrame, tolerance: 1) {
            failures.append("maximizing an aligned managed window did not maximize its workspace")
        }
        return failures
    }

    /// Resizing and maximizing can finish after the release, and the press can reach a window other than the one
    /// being resized, e.g. a background tab behind the pane when the resize area lies outside the window.
    static func runManagedWindowSettledFollowChecks() -> [String] {
        let model = Model(windowCount: 3)
        let controller = WorkspaceController(name: "Settled follow \(UUID())", access: access(for: model))
        controller.managedWindowMoveAction = .follow
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        controller.session.add(model.windows.map {
            WindowCandidate(element: $0.element, application: .current, title: "Settled follow")
        })
        controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        controller.window.setFrame(NSRect(x: 160, y: 160, width: 900, height: 600), display: true)
        controller.window.orderFrontRegardless()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        func settle(until condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(1.5)
            while !condition(), Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
        }
        func modelIndex(_ id: UUID) -> Int? {
            controller.session.managedByID[id].flatMap { try? model.index(of: $0.candidate.element) }
        }
        let visible = controller.session.cells.compactMap { $0 }
        guard visible.count == 2, let resizedID = visible.first, let resized = modelIndex(resizedID),
              let hiddenID = controller.session.windows.map(\.id).first(where: { !visible.contains($0) }),
              let hidden = modelIndex(hiddenID),
              let pane = controller.session.alignedFrame(for: resizedID),
              let other = controller.session.alignedFrame(for: visible[1])
        else { return ["settled-follow fixture did not show two panes and a background tab"] }
        let processID = ProcessInfo.processInfo.processIdentifier
        var failures: [String] = []

        let workspaceBeforeResize = controller.window.frame
        let pressedBackgroundTab = WindowServerWindow(
            id: CGWindowID(hidden + 1), processID: processID, frame: model.windows[hidden].frame
        )
        _ = controller.beginManagedWindowDrag(windowServerWindow: pressedBackgroundTab)
        let resizesLeft = pane.minX < other.minX
        if resizesLeft { model.windows[resized].frame.origin.x -= 50 }
        model.windows[resized].frame.size.width += 50
        controller.windowsChangedOutsideWorkspace(model.windows[resized].element)
        controller.finishManagedWindowDrag()
        settle { controller.window.frame.width > workspaceBeforeResize.width + 40 }
        let expectedResize = NSRect(
            x: workspaceBeforeResize.minX - (resizesLeft ? 50 : 0), y: workspaceBeforeResize.minY,
            width: workspaceBeforeResize.width + 50, height: workspaceBeforeResize.height
        )
        if !WindowGeometry.fits(controller.window.frame, requested: expectedResize, tolerance: 1) {
            failures.append(
                "resizing an outer edge while the press reached a background tab did not resize the workspace: "
                    + "\(workspaceBeforeResize) -> \(controller.window.frame)"
            )
        }

        guard let screen = controller.window.screen, let primaryScreen = NSScreen.screens.first else {
            return failures + ["settled-follow fixture could not find its screen"]
        }
        let maximized = WindowGeometry.accessibilityRect(
            from: screen.visibleFrame, primaryScreenTop: primaryScreen.frame.maxY
        )
        settle { false }
        let zoomStart = WindowServerWindow(
            id: CGWindowID(resized + 1), processID: processID, frame: model.windows[resized].frame
        )
        guard controller.beginManagedWindowDrag(windowServerWindow: zoomStart) else {
            return failures + ["settled-follow fixture could not capture the window to maximize"]
        }
        controller.finishManagedWindowDrag()
        model.windows[resized].frame = maximized
        controller.windowsChangedOutsideWorkspace(model.windows[resized].element)
        settle { WindowGeometry.fits(controller.window.frame, requested: screen.visibleFrame, tolerance: 1) }
        if !WindowGeometry.fits(controller.window.frame, requested: screen.visibleFrame, tolerance: 1) {
            failures.append("a maximize that finished after the release did not maximize the workspace")
        }

        settle { false }
        model.windows[resized].frame = maximized
        controller.windowsChangedOutsideWorkspace(model.windows[resized].element)
        settle { model.windows[resized].frame != maximized }
        if let fitted = controller.session.alignedFrame(for: resizedID),
           model.windows[resized].frame == maximized || model.windows[resized].frame != fitted
        {
            failures.append(
                "maximizing a window in a maximized workspace left it out of its pane: \(model.windows[resized].frame)"
            )
        }
        return failures
    }

    static func runManagedWindowTileFollowChecks() -> [String] {
        let model = Model(windowCount: 2)
        let controller = WorkspaceController(name: "Tile follow \(UUID())", access: access(for: model))
        controller.managedWindowMoveAction = .follow
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        guard let screen = NSScreen.screens.first else { return ["tile-follow fixture could not find a screen"] }
        let visible = screen.visibleFrame
        let axVisible = WindowGeometry.accessibilityRect(from: visible, primaryScreenTop: screen.frame.maxY)
        controller.session.add(model.windows.map {
            WindowCandidate(element: $0.element, application: .current, title: "Tile follow")
        })
        controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        let start = NSRect(x: visible.midX - 450, y: visible.midY - 300, width: 900, height: 600)
        controller.window.setFrame(start, display: true)
        controller.window.orderFrontRegardless()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        guard let leaderID = controller.session.cells.first ?? nil,
              let leader = controller.session.managedByID[leaderID]
                  .flatMap({ try? model.index(of: $0.candidate.element) })
        else { return ["tile-follow fixture did not show its windows"] }
        let processID = ProcessInfo.processInfo.processIdentifier
        func sample() -> WindowServerWindow {
            WindowServerWindow(id: CGWindowID(leader + 1), processID: processID, frame: model.windows[leader].frame)
        }
        func settle(until condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(1.5)
            while !condition(), Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
        }
        func interpolate(_ from: CGRect, _ to: CGRect, _ progress: CGFloat) -> CGRect {
            CGRect(
                x: from.minX + (to.minX - from.minX) * progress, y: from.minY + (to.minY - from.minY) * progress,
                width: from.width + (to.width - from.width) * progress,
                height: from.height + (to.height - from.height) * progress
            )
        }
        func move(to origin: CGPoint) {
            let from = model.windows[leader].frame
            for step in 1 ... 4 {
                model.windows[leader].frame = interpolate(
                    from, CGRect(origin: origin, size: from.size), CGFloat(step) / 4
                )
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
                controller.updateManagedWindowDrag(using: [sample()], mouseButtonDown: true)
            }
        }
        /// Presses the leader's title bar and drags it to `origin`.
        func drag(to origin: CGPoint) -> Bool {
            let frame = model.windows[leader].frame
            guard controller.beginManagedWindowDrag(
                windowServerWindow: sample(), pressLocation: CGPoint(x: frame.midX, y: frame.minY + 10)
            )
            else { return false }
            move(to: origin)
            return true
        }
        /// Animates the leader into `target` as macOS does, its app reporting each step.
        func animate(to target: CGRect, steps: Int = 6, buttonDown: Bool) {
            let from = model.windows[leader].frame
            for step in 1 ... steps {
                model.windows[leader].frame = interpolate(from, target, CGFloat(step) / CGFloat(steps))
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
                if buttonDown { controller.updateManagedWindowDrag(using: [sample()], mouseButtonDown: true) }
                controller.windowsChangedOutsideWorkspace(model.windows[leader].element, mouseButtonDown: buttonDown)
            }
        }
        func leaderIsAligned() -> Bool {
            controller.session.alignedFrame(for: leaderID).map {
                WindowGeometry.fits(model.windows[leader].frame, requested: $0, tolerance: 1)
            } ?? false
        }
        var failures: [String] = []
        let untiledSize = model.windows[leader].frame.size
        let tileWidth = (axVisible.width / 2).rounded()
        let workspaceTileWidth = max(tileWidth, controller.window.minSize.width)

        // Dropped across the left edge, the window is tiled into the left half after the release.
        let leftHalf = CGRect(x: axVisible.minX, y: axVisible.minY, width: tileWidth, height: axVisible.height)
        let leftTile = NSRect(x: visible.minX, y: visible.minY, width: workspaceTileWidth, height: visible.height)
        guard drag(to: CGPoint(x: axVisible.minX - 250, y: model.windows[leader].frame.minY - 40)) else {
            return ["tile-follow fixture could not capture its leader"]
        }
        controller.finishManagedWindowDrag()
        animate(to: leftHalf, buttonDown: false)
        settle { WindowGeometry.fits(controller.window.frame, requested: leftTile, tolerance: 1) && leaderIsAligned() }
        if !WindowGeometry.fits(controller.window.frame, requested: leftTile, tolerance: 1) || !leaderIsAligned() {
            failures.append(
                "a window tiled into the left half after the release did not tile its workspace: workspace "
                    + "\(controller.window.frame), expected \(leftTile), window \(model.windows[leader].frame)"
            )
        }

        // Dragged by its title bar again, the window gets back its size from before the tile while it moves.
        let tiled = model.windows[leader].frame
        guard drag(to: CGPoint(x: tiled.minX + 30, y: tiled.minY + 20)) else {
            return failures + ["tile-follow fixture could not capture its tiled leader"]
        }
        animate(
            to: CGRect(origin: CGPoint(x: tiled.minX + 80, y: tiled.minY + 40), size: untiledSize), buttonDown: true
        )
        move(to: CGPoint(x: tiled.minX + 140, y: tiled.minY + 70))
        let released = model.windows[leader].frame
        controller.finishManagedWindowDrag()
        settle { leaderIsAligned() && controller.window.frame.size == start.size }
        if abs(controller.window.frame.width - start.width) > 1 || abs(controller.window.frame.height - start.height) >
            1
            || !WindowGeometry.fits(model.windows[leader].frame, requested: released, tolerance: 1)
        {
            failures.append(
                "dragging a tiled window did not restore its workspace's size around it: workspace "
                    + "\(controller.window.frame), window \(released) -> \(model.windows[leader].frame)"
            )
        }

        // The release can be handled after macOS started tiling the window, here into the right half.
        settle { false }
        let rightHalf = CGRect(
            x: axVisible.maxX - tileWidth,
            y: axVisible.minY,
            width: tileWidth,
            height: axVisible.height
        )
        let rightTile = NSRect(
            x: visible.maxX - workspaceTileWidth, y: visible.minY, width: workspaceTileWidth, height: visible.height
        )
        guard drag(to: CGPoint(x: axVisible.maxX - model.windows[leader].frame.width + 250, y: tiled.minY + 100)) else {
            return failures + ["tile-follow fixture could not capture its leader again"]
        }
        let dropped = model.windows[leader].frame
        model.windows[leader].frame = interpolate(dropped, rightHalf, 1.0 / 6)
        controller.finishManagedWindowDrag()
        animate(to: rightHalf, steps: 5, buttonDown: false)
        settle { WindowGeometry.fits(controller.window.frame, requested: rightTile, tolerance: 1) && leaderIsAligned() }
        if !WindowGeometry.fits(controller.window.frame, requested: rightTile, tolerance: 1) || !leaderIsAligned() {
            failures.append(
                "a window tiled while its release was handled did not tile its workspace: workspace "
                    + "\(controller.window.frame), expected \(rightTile), window \(model.windows[leader].frame)"
            )
        }

        // macOS's animation back to the size from before the tile passes sizes within rounding of it before reaching it.
        settle { false }
        let tiledAgain = model.windows[leader].frame
        guard drag(to: CGPoint(x: tiledAgain.minX - 30, y: tiledAgain.minY + 20)) else {
            return failures + ["tile-follow fixture could not capture its tiled leader again"]
        }
        let untiledOrigin = CGPoint(x: tiledAgain.minX - 200, y: tiledAgain.minY + 60)
        animate(
            to: CGRect(
                origin: CGPoint(x: untiledOrigin.x + 40, y: untiledOrigin.y),
                size: CGSize(width: untiledSize.width - 9, height: untiledSize.height)
            ),
            steps: 4, buttonDown: true
        )
        animate(to: CGRect(origin: untiledOrigin, size: untiledSize), steps: 1, buttonDown: true)
        move(to: CGPoint(x: untiledOrigin.x - 60, y: untiledOrigin.y + 50))
        let untiledRelease = model.windows[leader].frame
        controller.finishManagedWindowDrag()
        settle { leaderIsAligned() && controller.window.frame.size == start.size }
        if abs(controller.window.frame.width - start.width) > 1 || abs(controller.window.frame.height - start.height) >
            1
            || !WindowGeometry.fits(model.windows[leader].frame, requested: untiledRelease, tolerance: 1)
            || !leaderIsAligned()
        {
            failures.append(
                "a tiled window whose size passed near its untiled size was not followed: workspace "
                    + "\(controller.window.frame), window \(untiledRelease) -> \(model.windows[leader].frame)"
            )
        }

        // The tile's animation can still be running when the frames are first checked after the release, e.g. while the
        // app is too busy to report it.
        settle { false }
        guard drag(to: CGPoint(
            x: axVisible.maxX - model.windows[leader].frame.width + 250,
            y: model.windows[leader].frame.minY - 30
        )) else {
            return failures + ["tile-follow fixture could not capture its untiled leader"]
        }
        let droppedAtEdge = model.windows[leader].frame
        controller.finishManagedWindowDrag()
        for step in 1 ... 3 {
            model.windows[leader].frame = interpolate(droppedAtEdge, rightHalf, CGFloat(step) / 6)
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            controller.windowsChangedOutsideWorkspace(model.windows[leader].element, mouseButtonDown: false)
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.45))
        animate(to: rightHalf, steps: 3, buttonDown: false)
        settle { WindowGeometry.fits(controller.window.frame, requested: rightTile, tolerance: 1) && leaderIsAligned() }
        if !WindowGeometry.fits(controller.window.frame, requested: rightTile, tolerance: 1) || !leaderIsAligned() {
            failures.append(
                "a window whose tile was still animating when its frames were checked did not tile its workspace: "
                    + "workspace \(controller.window.frame), expected \(rightTile), window "
                    + "\(model.windows[leader].frame)"
            )
        }
        return failures
    }

    /// A busy app can apply one of WindowDock's earlier frame requests after a later one, or keep reporting the frame it
    /// had before a request; that frame is not the user's resize, so it must not pull the workspace back while it is
    /// resized or maximized from its tab bar.
    static func runManagedWindowLateFrameChecks() -> [String] {
        let model = Model(windowCount: 1)
        let controller = WorkspaceController(name: "Late frame \(UUID())", access: access(for: model))
        controller.managedWindowMoveAction = .follow
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        guard let screen = NSScreen.main else { return ["late-frame fixture could not find a screen"] }
        let visible = screen.visibleFrame
        // At the screen's top-left, resizing and maximizing keep the pane's left and top edges where they are.
        let start = NSRect(x: visible.minX, y: visible.maxY - 600, width: 900, height: 600)
        controller.window.setFrame(start, display: true)
        controller.window.orderFrontRegardless()
        controller.session.add(
            WindowCandidate(element: model.windows[0].element, application: .current, title: "Late frame")
        )
        func settle(_ seconds: TimeInterval) {
            RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        }
        settle(0.5)
        guard let id = controller.session.windows.first?.id, let narrow = controller.session.alignedFrame(for: id)
        else { return ["late-frame fixture did not align its window"] }
        var failures: [String] = []
        // The window was aligned a while before the user changes the workspace.
        let idle = 3.2

        // Dragging the workspace's right edge, as at its tab bar's end.
        settle(idle)
        let wider = NSRect(x: start.minX, y: start.minY, width: start.width + 120, height: start.height)
        controller.window.setWorkspaceFrame(wider)
        model.windows[0].frame = narrow
        controller.windowsChangedOutsideWorkspace(model.windows[0].element, mouseButtonDown: true)
        if controller.window.frame != wider {
            failures.append(
                "a late frame request pulled the workspace back while its edge was dragged: \(controller.window.frame)"
            )
        }
        settle(1)
        if controller.window.frame != wider
            || controller.session.alignedFrame(for: id).map({ model.windows[0].frame != $0 }) != false
        {
            failures.append(
                "a late frame request during a workspace resize was followed instead of refitted: "
                    + "workspace \(controller.window.frame), window \(model.windows[0].frame)"
            )
        }

        // Dragging the tab bar's top edge down; the busy app has applied the new size but not yet the new position.
        guard let beforeTopResize = controller.session.alignedFrame(for: id) else {
            return failures + ["late-frame fixture lost its aligned window"]
        }
        settle(idle)
        let lower = NSRect(x: wider.minX, y: wider.minY, width: wider.width, height: wider.height - 80)
        controller.window.setWorkspaceFrame(lower)
        guard let afterTopResize = controller.session.alignedFrame(for: id), afterTopResize != beforeTopResize else {
            return failures + ["late-frame fixture did not align its window after a top-edge resize"]
        }
        model.windows[0].frame = CGRect(origin: beforeTopResize.origin, size: afterTopResize.size)
        controller.windowsChangedOutsideWorkspace(model.windows[0].element, mouseButtonDown: true)
        if controller.window.frame != lower {
            failures.append(
                "a partly applied frame request pulled the workspace back while its top edge was dragged: "
                    + "\(controller.window.frame)"
            )
        }
        settle(1)
        if controller.window.frame != lower
            || controller.session.alignedFrame(for: id).map({ model.windows[0].frame != $0 }) != false
        {
            failures.append(
                "a partly applied frame request during a top-edge resize was followed instead of refitted: "
                    + "workspace \(controller.window.frame), window \(model.windows[0].frame)"
            )
        }

        guard let beforeZoom = controller.session.alignedFrame(for: id) else {
            return failures + ["late-frame fixture lost its aligned window"]
        }
        settle(idle)
        controller.window.toggleMaximize()
        model.windows[0].frame = beforeZoom
        controller.windowsChangedOutsideWorkspace(model.windows[0].element, mouseButtonDown: false)
        settle(1)
        if !WindowGeometry.fits(controller.window.frame, requested: visible, tolerance: 1) {
            failures.append(
                "a late frame request after maximizing the workspace restored its size: \(controller.window.frame)"
            )
        }
        if controller.session.alignedFrame(for: id).map({ model.windows[0].frame != $0 }) != false {
            failures.append("a late frame request after maximizing left the window out of its pane")
        }
        return failures
    }

    /// Runs steps one at a time from the run loop, including while AppKit tracks the mouse.
    @MainActor
    private final class RunLoopSteps: NSObject {
        private var pending: [() -> Void]
        private var timer: Timer?

        init(_ steps: [() -> Void]) {
            pending = steps
            super.init()
            let timer = Timer(
                timeInterval: 0.05, target: self, selector: #selector(step), userInfo: nil, repeats: true
            )
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        @objc private func step() {
            guard !pending.isEmpty else { return cancel() }
            pending.removeFirst()()
        }

        func cancel() {
            timer?.invalidate()
            pending.removeAll()
        }
    }

    /// Resizing or maximizing the workspace from its tab bar realigns its windows. A busy app's frames meanwhile and
    /// shortly afterwards, including requests whose Accessibility call timed out, are not the user's and must not pull
    /// the workspace back. With the tab bar hidden, its revealed bar still resizes the workspace at the workspace's edges.
    static func runOwnWorkspaceResizeFollowChecks() -> [String] {
        let model = Model(windowCount: 1)
        let controller = WorkspaceController(name: "Own resize \(UUID())", access: access(for: model))
        controller.managedWindowMoveAction = .follow
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        guard let screen = NSScreen.main, let primary = NSScreen.screens.first,
              let chrome = controller.window.contentView as? WorkspaceChromeView
        else { return ["own-resize fixture could not find a screen or its workspace view"] }
        let visible = screen.visibleFrame
        let start = NSRect(x: visible.minX, y: visible.maxY - 600, width: 900, height: 600)
        controller.window.setFrame(start, display: true)
        controller.window.orderFrontRegardless()
        controller.session.add(
            WindowCandidate(element: model.windows[0].element, application: .current, title: "Own resize")
        )
        func settle(_ seconds: TimeInterval) {
            RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        }
        settle(0.5)
        guard let id = controller.session.windows.first?.id, controller.session.alignedFrame(for: id) != nil
        else { return ["own-resize fixture did not align its window"] }
        func windowFitsPane() -> Bool {
            controller.session.alignedFrame(for: id).map { model.windows[0].frame == $0 } == true
        }
        func press(_ point: NSPoint, in window: NSWindow, clickCount: Int = 1) -> NSEvent? {
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: clickCount, pressure: 1
            )
        }
        /// Mouse events at an offset from a screen point; they stay in this application's queue.
        func mouseEvents(from screenPoint: NSPoint, _ moves: [(CGEventType, CGVector)]) -> [NSEvent] {
            moves.compactMap { type, offset in
                CGEvent(
                    mouseEventSource: nil, mouseType: type,
                    mouseCursorPosition: CGPoint(
                        x: screenPoint.x + offset.dx, y: primary.frame.maxY - (screenPoint.y + offset.dy)
                    ),
                    mouseButton: .left
                )
                .flatMap { NSEvent(cgEvent: $0) }
            }
        }
        var failures: [String] = []
        // The window was aligned a while before the user changes the workspace.
        let idle = 3.2

        // Dragging the workspace's right edge; meanwhile the busy app shows a size between two of WindowDock's requests.
        settle(idle)
        let edgePoint = NSPoint(x: start.width - 2, y: start.height / 2)
        let edgeEvents = mouseEvents(
            from: controller.window.convertPoint(toScreen: edgePoint),
            [(.leftMouseDragged, CGVector(dx: 40, dy: 0)), (.leftMouseDragged, CGVector(dx: 80, dy: 0)),
             (.leftMouseDragged, CGVector(dx: 120, dy: 0)), (.leftMouseUp, CGVector(dx: 120, dy: 0))]
        )
        guard edgeEvents.count == 4, let edgeDown = press(edgePoint, in: controller.window) else {
            return ["own-resize fixture could not create mouse events"]
        }
        let steps = RunLoopSteps([
            { NSApp.postEvent(edgeEvents[0], atStart: false) },
            { NSApp.postEvent(edgeEvents[1], atStart: false) },
            {
                if let aligned = controller.session.alignedFrame(for: id) {
                    model.windows[0].frame = CGRect(
                        origin: aligned.origin, size: CGSize(width: aligned.width - 20, height: aligned.height)
                    )
                }
                controller.windowsChangedOutsideWorkspace(model.windows[0].element, mouseButtonDown: true)
            },
            { NSApp.postEvent(edgeEvents[2], atStart: false) },
            { NSApp.postEvent(edgeEvents[3], atStart: false) },
        ])
        chrome.trackFrameChange(with: edgeDown)
        steps.cancel()
        settle(1)
        let wider = NSRect(x: start.minX, y: start.minY, width: start.width + 120, height: start.height)
        if controller.window.frame != wider || !windowFitsPane() {
            failures.append(
                "a busy app's frame while the workspace's edge was dragged pulled the workspace back: "
                    + "workspace \(controller.window.frame), expected \(wider), window \(model.windows[0].frame)"
            )
        }

        // The app applies a request whose Accessibility call timed out, after WindowDock's next request.
        controller.window.setWorkspaceFrame(wider)
        settle(idle)
        var timedOut: CGRect?
        model.onSetFrame = { _, frame in
            guard timedOut == nil else { return }
            timedOut = frame
            throw WindowAccessError(operation: kAXSizeAttribute, code: .cannotComplete)
        }
        controller.window.setWorkspaceFrame(
            NSRect(x: wider.minX, y: wider.minY, width: wider.width - 60, height: wider.height)
        )
        model.onSetFrame = nil
        let narrower = NSRect(x: wider.minX, y: wider.minY, width: wider.width - 120, height: wider.height)
        controller.window.setWorkspaceFrame(narrower)
        // Later than the workspace's own change settles, but soon after the request.
        settle(1.8)
        if let timedOut {
            model.windows[0].frame = timedOut
            controller.windowsChangedOutsideWorkspace(model.windows[0].element, mouseButtonDown: false)
        } else {
            failures.append("own-resize fixture did not time out a frame request")
        }
        settle(1)
        if controller.window.frame != narrower || !windowFitsPane() {
            failures.append(
                "an app applying a timed-out frame request late changed the workspace: "
                    + "workspace \(controller.window.frame), expected \(narrower), window \(model.windows[0].frame)"
            )
        }

        // Double-clicking the tab bar maximizes the workspace; the busy app shows a frame from before it settled.
        controller.window.setWorkspaceFrame(narrower)
        settle(idle)
        guard let beforeZoom = controller.session.alignedFrame(for: id),
              let zoomDown = press(
                  NSPoint(x: narrower.width / 2, y: narrower.height - 16), in: controller.window, clickCount: 2
              )
        else { return failures + ["own-resize fixture lost its aligned window"] }
        chrome.trackFrameChange(with: zoomDown)
        model.windows[0].frame = CGRect(
            origin: beforeZoom.origin, size: CGSize(width: beforeZoom.width - 60, height: beforeZoom.height - 40)
        )
        controller.windowsChangedOutsideWorkspace(model.windows[0].element, mouseButtonDown: false)
        settle(1)
        if !WindowGeometry.fits(controller.window.frame, requested: visible, tolerance: 1) || !windowFitsPane() {
            failures.append(
                "a busy app's frame after maximizing from the tab bar restored the workspace: "
                    + "workspace \(controller.window.frame), window \(model.windows[0].frame)"
            )
        }

        // The revealed auto-hidden tab bar covers the workspace's top and right edges; they still resize it.
        let lowered = NSRect(x: visible.minX + 40, y: visible.maxY - 700, width: 900, height: 600)
        controller.window.setWorkspaceFrame(lowered)
        controller.setAutoHideTabs(true)
        chrome.setAutoHiddenToolbarVisible(true)
        settle(0.3)
        guard let panel = chrome.autoHiddenToolbarPanel, let content = panel.contentView else {
            return failures + ["own-resize fixture did not reveal its auto-hidden tab bar"]
        }
        func isFreeSpace(_ point: NSPoint) -> Bool {
            guard var view = content.hitTest(point) else { return false }
            while true {
                if view is NSControl || view is NSScrollView { return false }
                guard let parent = view.superview else { return true }
                view = parent
            }
        }
        let bandPoints: [(String, NSPoint?, CGVector, NSRect)] = [
            (
                "right", stride(from: content.bounds.midY, to: content.bounds.minY, by: -2)
                    .map { NSPoint(x: content.bounds.maxX - 2, y: $0) }.first(where: isFreeSpace),
                CGVector(dx: 50, dy: 0),
                NSRect(x: lowered.minX, y: lowered.minY, width: lowered.width + 50, height: lowered.height)
            ),
            (
                "top", stride(from: content.bounds.midX, to: content.bounds.maxX - 40, by: 4)
                    .map { NSPoint(x: $0, y: content.bounds.maxY - 2) }.first(where: isFreeSpace),
                CGVector(dx: 0, dy: 30),
                NSRect(x: lowered.minX, y: lowered.minY, width: lowered.width, height: lowered.height + 30)
            ),
        ]
        for (edge, point, offset, expected) in bandPoints {
            controller.window.setWorkspaceFrame(lowered)
            chrome.updateToolbarPanelFrame()
            guard let point, let down = press(point, in: panel) else {
                failures.append("the auto-hidden tab bar had no free space at the workspace's \(edge) edge")
                continue
            }
            let moves = mouseEvents(
                from: panel.convertPoint(toScreen: point), [(.leftMouseDragged, offset), (.leftMouseUp, offset)]
            )
            guard moves.count == 2 else { return failures + ["own-resize fixture could not create mouse events"] }
            moves.forEach { NSApp.postEvent($0, atStart: false) }
            panel.sendEvent(down)
            while NSApp.nextEvent(
                matching: [.leftMouseDragged, .leftMouseUp], until: Date(), inMode: .default, dequeue: true
            ) != nil {}
            if controller.window.frame != expected {
                failures.append(
                    "dragging the auto-hidden tab bar at the workspace's \(edge) edge did not resize it: "
                        + "\(lowered) -> \(controller.window.frame), expected \(expected)"
                )
            }
        }
        controller.setAutoHideTabs(false)
        return failures
    }

    /// Resizing a window's edge changes the workspace or its divider while the mouse is still down.
    static func runManagedWindowLiveResizeChecks() -> [String] {
        let model = Model(windowCount: 2)
        let controller = WorkspaceController(name: "Live resize \(UUID())", access: access(for: model))
        controller.managedWindowMoveAction = .follow
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        controller.session.add(model.windows.map {
            WindowCandidate(element: $0.element, application: .current, title: "Live resize")
        })
        controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        controller.window.setFrame(NSRect(x: 160, y: 160, width: 900, height: 600), display: true)
        controller.window.orderFrontRegardless()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        func pump(_ seconds: TimeInterval = 0.05, until condition: () -> Bool = { false }) {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition(), Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
        }
        func modelIndex(_ id: UUID) -> Int? {
            controller.session.managedByID[id].flatMap { try? model.index(of: $0.candidate.element) }
        }
        let visible = controller.session.cells.compactMap { $0 }.sorted {
            (controller.session.alignedFrame(for: $0)?.minX ?? 0) <
                (controller.session.alignedFrame(for: $1)?.minX ?? 0)
        }
        guard visible.count == 2, let leader = modelIndex(visible[0]), let peer = modelIndex(visible[1]) else {
            return ["live-resize fixture did not show two panes"]
        }
        let leaderID = visible[0]
        let processID = ProcessInfo.processInfo.processIdentifier
        func sample() -> WindowServerWindow {
            WindowServerWindow(id: CGWindowID(leader + 1), processID: processID, frame: model.windows[leader].frame)
        }
        func fits(_ index: Int, _ expected: CGRect) -> Bool {
            WindowGeometry.fits(model.windows[index].frame, requested: expected, tolerance: 1)
        }
        func leaderFitsPane(_ expected: CGRect) -> Bool {
            fits(leader, expected) && controller.session.alignedFrame(for: leaderID).map {
                WindowGeometry.fits($0, requested: expected, tolerance: 1)
            } == true
        }
        var failures: [String] = []

        let workspaceStart = controller.window.frame
        let leaderStart = model.windows[leader].frame
        let peerStart = model.windows[peer].frame
        guard controller.beginManagedWindowDrag(windowServerWindow: sample()) else {
            return ["live-resize fixture could not capture its leader"]
        }
        model.windows[leader].frame.origin.x -= 50
        model.windows[leader].frame.size.width += 50
        let firstOuterFrame = model.windows[leader].frame
        controller.updateManagedWindowDrag(using: [sample()], mouseButtonDown: true)
        let firstOuterWorkspace = NSRect(
            x: workspaceStart.minX - 50, y: workspaceStart.minY,
            width: workspaceStart.width + 50, height: workspaceStart.height
        )
        if !WindowGeometry.fits(controller.window.frame, requested: firstOuterWorkspace, tolerance: 1) {
            failures.append(
                "the workspace did not follow an outer-edge resize while the mouse was down: "
                    + "\(workspaceStart) -> \(controller.window.frame)"
            )
        }
        if model.windows[leader].frame != firstOuterFrame {
            failures.append("following a live resize moved the window being resized: \(model.windows[leader].frame)")
        }
        if !fits(peer, peerStart) {
            failures.append(
                "an outer-edge resize changed the other pane instead of only the resized one: "
                    + "\(peerStart) -> \(model.windows[peer].frame)"
            )
        }
        pump()
        model.windows[leader].frame.origin.x -= 30
        model.windows[leader].frame.size.width += 30
        controller.updateManagedWindowDrag(using: [sample()], mouseButtonDown: true)
        let lastOuterWorkspace = NSRect(
            x: workspaceStart.minX - 80, y: workspaceStart.minY,
            width: workspaceStart.width + 80, height: workspaceStart.height
        )
        if !WindowGeometry.fits(controller.window.frame, requested: lastOuterWorkspace, tolerance: 1) {
            failures.append(
                "a later resize sample did not set the workspace from the drag's start: \(controller.window.frame)"
            )
        }
        controller.finishManagedWindowDrag()
        let outerLeader = CGRect(
            x: leaderStart.minX - 80, y: leaderStart.minY, width: leaderStart.width + 80, height: leaderStart.height
        )
        pump(0.6)
        if !WindowGeometry.fits(controller.window.frame, requested: lastOuterWorkspace, tolerance: 1)
            || !leaderFitsPane(outerLeader) || !fits(peer, peerStart)
        {
            failures.append(
                "a live outer-edge resize did not end with each window in its pane: "
                    + "\(controller.window.frame), \(model.windows[leader].frame), \(model.windows[peer].frame)"
            )
        }

        guard controller.beginManagedWindowDrag(windowServerWindow: sample()) else {
            return failures + ["live-resize fixture could not capture its leader for the divider"]
        }
        model.windows[leader].frame.size.width += 60
        let dividerFrame = model.windows[leader].frame
        controller.updateManagedWindowDrag(using: [sample()], mouseButtonDown: true)
        let dividerPeer = CGRect(
            x: peerStart.minX + 60, y: peerStart.minY, width: peerStart.width - 60, height: peerStart.height
        )
        if !fits(peer, dividerPeer) {
            failures.append(
                "the neighbouring pane did not follow an inner-edge resize while the mouse was down: "
                    + "\(peerStart) -> \(model.windows[peer].frame)"
            )
        }
        pump()
        if model.windows[leader].frame != dividerFrame {
            failures.append("moving a divider live moved the window being resized: \(model.windows[leader].frame)")
        }
        controller.finishManagedWindowDrag()
        pump(0.6)
        if !leaderFitsPane(dividerFrame) || !fits(peer, dividerPeer) {
            failures.append(
                "a live inner-edge resize did not end with both windows in their panes: "
                    + "\(model.windows[leader].frame), \(model.windows[peer].frame)"
            )
        }

        let workspaceBeforeSmallResize = controller.window.frame
        guard controller.beginManagedWindowDrag(windowServerWindow: sample()) else {
            return failures + ["live-resize fixture could not capture its leader for a small resize"]
        }
        model.windows[leader].frame.origin.x -= 8
        model.windows[leader].frame.size.width += 8
        controller.updateManagedWindowDrag(using: [sample()], mouseButtonDown: true)
        if controller.window.frame != workspaceBeforeSmallResize {
            failures.append("a small left-edge resize moved the workspace while the mouse was down")
        }
        controller.finishManagedWindowDrag()
        pump(0.6)
        if controller.window.frame != workspaceBeforeSmallResize || !leaderFitsPane(dividerFrame) {
            failures.append(
                "a small left-edge resize was not put back into its pane: "
                    + "\(controller.window.frame), \(model.windows[leader].frame)"
            )
        }

        // A press just outside the window's edge reaches the workspace, so no window was captured at the press.
        let workspaceBeforeAdoption = controller.window.frame
        model.windows[leader].frame.origin.x -= 40
        model.windows[leader].frame.size.width += 40
        let adoptedLeader = model.windows[leader].frame
        controller.windowsChangedOutsideWorkspace(model.windows[leader].element, mouseButtonDown: true)
        let adoptedWorkspace = NSRect(
            x: workspaceBeforeAdoption.minX - 40, y: workspaceBeforeAdoption.minY,
            width: workspaceBeforeAdoption.width + 40, height: workspaceBeforeAdoption.height
        )
        if !controller.isTrackingManagedWindowDrag
            || !WindowGeometry.fits(controller.window.frame, requested: adoptedWorkspace, tolerance: 1)
        {
            failures.append(
                "a resize the press did not reach was not followed while the mouse was down: "
                    + "\(workspaceBeforeAdoption) -> \(controller.window.frame)"
            )
        }
        controller.finishManagedWindowDrag()
        pump(0.6)
        if !WindowGeometry.fits(controller.window.frame, requested: adoptedWorkspace, tolerance: 1)
            || !leaderFitsPane(adoptedLeader) || !fits(peer, dividerPeer)
        {
            failures.append(
                "a resize the press did not reach did not end with each window in its pane: "
                    + "\(controller.window.frame), \(model.windows[leader].frame), \(model.windows[peer].frame)"
            )
        }

        // Drag WindowDock's divider before the app finishes its preceding resize.
        guard let chrome = controller.window.contentView as? WorkspaceChromeView,
              controller.beginManagedWindowDrag(windowServerWindow: sample())
        else { return failures + ["could not start the resize before a divider drag"] }
        model.windows[leader].frame.size.width += 50
        controller.finishManagedWindowDrag()
        let stage = chrome.stage
        let left = stage.areas[0].frame
        let start = stage.convert(NSPoint(x: left.maxX + stage.dividerThickness / 2, y: left.midY), to: nil)
        let end = NSPoint(x: start.x - 90, y: start.y)
        func event(_ type: NSEvent.EventType, at location: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: 0,
                windowNumber: controller.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            )!
        }
        NSApp.postEvent(event(.leftMouseDragged, at: end), atStart: false)
        NSApp.postEvent(event(.leftMouseUp, at: end), atStart: false)
        stage.mouseDown(with: event(.leftMouseDown, at: start))
        controller.syncIfVisible()
        var expectedLeft = adoptedLeader
        expectedLeft.size.width -= 40
        var expectedRight = dividerPeer
        expectedRight.origin.x -= 40
        expectedRight.size.width += 40
        pump(0.6)
        if !leaderFitsPane(expectedLeft) || !fits(peer, expectedRight) {
            failures.append(
                "settling a previous window resize undid a divider drag: "
                    + "\(model.windows[leader].frame), expected \(expectedLeft)"
            )
        }

        // A busy neighbour can report an intermediate size after the user releases the resized window.
        guard controller.beginManagedWindowDrag(windowServerWindow: sample()) else {
            return failures + ["could not start an inner-edge resize with a busy neighbour"]
        }
        model.windows[leader].frame.size.width += 70
        let finalLeader = model.windows[leader].frame
        controller.updateManagedWindowDrag(using: [sample()], mouseButtonDown: true)
        controller.finishManagedWindowDrag()
        let finalPeer = model.windows[peer].frame
        // The second notification arrives after the first refit.
        for lag in [35.0, 20.0] {
            model.windows[peer].frame.origin.x -= lag
            model.windows[peer].frame.size.width += lag
            controller.windowsChangedOutsideWorkspace(model.windows[peer].element, mouseButtonDown: false)
            pump(0.55)
            if !leaderFitsPane(finalLeader) || !fits(peer, finalPeer) {
                failures.append(
                    "a neighbour's late resize pulled the divider back: "
                        + "\(model.windows[leader].frame), expected \(finalLeader)"
                )
            }
        }

        // The new drag ends 5 points from an earlier divider position, not at that old request.
        guard controller.beginManagedWindowDrag(windowServerWindow: sample()) else {
            return failures + ["could not start the next inner-edge resize"]
        }
        model.windows[leader].frame.size.width -= 40
        controller.finishManagedWindowDrag()
        model.windows[leader].frame.size.width -= 25
        let lateLeader = model.windows[leader].frame
        controller.windowsChangedOutsideWorkspace(model.windows[leader].element, mouseButtonDown: false)
        pump(0.55)
        if !leaderFitsPane(lateLeader) {
            failures.append("the resized window's final size was mistaken for an earlier split: "
                + "\(model.windows[leader].frame), expected \(lateLeader)")
        }
        return failures
    }

    /// Minimizing a shown window minimizes its workspace, and restoring it brings the workspace back.
    /// The workspace lags behind a dragged window drawn in front of it, so the window's pane must stay opaque while it
    /// is dragged; otherwise the windows behind the workspace show through where the pane lags.
    static func runManagedWindowDragConcealmentChecks() -> [String] {
        let model = Model(windowCount: 2)
        var client = access(for: model)
        client.windowID = { element in
            model.windows.firstIndex { CFEqual($0.element, element) }.map { CGWindowID($0 + 1) }
        }
        let controller = WorkspaceController(name: "Drag concealment \(UUID())", access: client)
        controller.managedWindowMoveAction = .follow
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        controller.session.add(model.windows.map {
            WindowCandidate(element: $0.element, application: .current, title: "Drag concealment")
        })
        controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        controller.window.setFrame(NSRect(x: 160, y: 160, width: 900, height: 600), display: true)
        controller.window.orderFrontRegardless()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        guard let workspace = controller.window.contentView as? WorkspaceBackgroundView,
              workspace.gridContentAreas.count == 2,
              let leaderID = controller.session.cells[0],
              let leader = controller.session.managedByID[leaderID].flatMap({
                  try? model.index(of: $0.candidate.element)
              })
        else { return ["drag-concealment fixture did not show two panes"] }
        func reveals(_ cell: Int) -> Bool {
            let area = workspace.gridContentAreas[cell]
            let pane = workspace.convert(area.bounds, from: area)
            return workspace.visibleContentRects.contains { $0.intersects(pane) }
        }
        guard reveals(0), reveals(1) else {
            return ["drag-concealment fixture did not show its windows through the workspace"]
        }
        let processID = ProcessInfo.processInfo.processIdentifier
        func leaderSample() -> WindowServerWindow {
            WindowServerWindow(id: CGWindowID(leader + 1), processID: processID, frame: model.windows[leader].frame)
        }
        func workspaceSample() -> WindowServerWindow {
            WindowServerWindow(
                id: CGWindowID(controller.window.windowNumber), processID: processID, frame: controller.window.frame
            )
        }
        controller.liveFollowWindowServerSamples = { ids in
            model.windows.enumerated().compactMap { index, window in
                guard ids.contains(CGWindowID(index + 1)) else { return nil }
                return WindowServerWindow(
                    id: CGWindowID(index + 1), processID: processID, frame: window.frame, layer: 0
                )
            }
        }
        guard controller.beginManagedWindowDrag(windowServerWindow: leaderSample()) else {
            return ["drag-concealment fixture could not capture its leader"]
        }
        var failures: [String] = []
        model.windows[leader].frame.origin.x += 60
        // The WindowServer lists windows front to back.
        controller.updateManagedWindowDrag(using: [leaderSample(), workspaceSample()], mouseButtonDown: true)
        _ = controller.liveWindowMover.waitUntilIdle(timeout: 1)
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        if reveals(0) {
            failures.append("the dragged window's pane let the windows behind the workspace show through")
        }
        if !reveals(1) {
            failures.append("hiding the dragged window's pane also hid the other pane's window")
        }

        // E.g. a Command-drag moves a window without bringing it in front of the workspace.
        model.windows[leader].frame.origin.x += 30
        RunLoop.current.run(until: Date().addingTimeInterval(0.03))
        controller.updateManagedWindowDrag(using: [workspaceSample(), leaderSample()], mouseButtonDown: true)
        _ = controller.liveWindowMover.waitUntilIdle(timeout: 1)
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        if !reveals(0) {
            failures.append("a dragged window behind the workspace was hidden by its pane")
        }

        controller.updateManagedWindowDrag(using: [leaderSample(), workspaceSample()], mouseButtonDown: true)
        controller.finishManagedWindowDrag()
        if !reveals(0) || !reveals(1) {
            failures.append("the dragged window's pane stayed opaque after the drag")
        }
        return failures
    }

    /// A press on the auto-hidden tab bar in front of a pane's window reaches WindowDock, not the window behind it.
    static func runToolbarPressFollowChecks() -> [String] {
        let model = Model(windowCount: 1)
        let controller = WorkspaceController(name: "Toolbar press \(UUID())", access: access(for: model))
        controller.managedWindowMoveAction = .follow
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        guard let chrome = controller.window.contentView as? WorkspaceChromeView else {
            return ["toolbar-press fixture has no workspace view"]
        }
        let start = NSRect(x: 160, y: 160, width: 900, height: 600)
        controller.window.setFrame(start, display: true)
        controller.window.orderFrontRegardless()
        controller.session.add(
            WindowCandidate(element: model.windows[0].element, application: .current, title: "Toolbar press")
        )
        controller.setAutoHideTabs(true)
        chrome.setAutoHiddenToolbarVisible(true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        guard let panel = chrome.autoHiddenToolbarPanel, panel.isVisible, chrome.gridContentAreas.count == 1,
              let id = controller.session.cells[0], controller.session.alignedFrame(for: id) != nil
        else { return ["toolbar-press fixture did not reveal its auto-hidden tab bar over an aligned window"] }
        func revealsPane() -> Bool {
            let area = chrome.gridContentAreas[0]
            let pane = chrome.convert(area.bounds, from: area)
            return chrome.visibleContentRects.contains { $0.intersects(pane) }
        }
        let processID = ProcessInfo.processInfo.processIdentifier
        let windowID = CGWindowID(1)
        func windowSample() -> WindowServerWindow {
            WindowServerWindow(id: windowID, processID: processID, frame: model.windows[0].frame)
        }
        func workspaceSample() -> WindowServerWindow {
            WindowServerWindow(
                id: CGWindowID(controller.window.windowNumber), processID: processID, frame: controller.window.frame
            )
        }
        var press = ManagedWindowPress()
        // The pane's window is the first one beneath the bar once WindowDock's own windows are skipped.
        press.windowReceivingClick = { _, excluded in
            excluded.contains(CGWindowID(panel.windowNumber)) ? windowID : nil
        }
        press.windows = { [windowSample()] }
        var failures: [String] = []

        press.begin(
            at: NSPoint(x: panel.frame.midX, y: panel.frame.midY), reachedWindowDock: true, controllers: [controller]
        )
        if controller.isTrackingManagedWindowDrag {
            failures.append("pressing the auto-hidden tab bar started following the window behind it")
        }
        // While the button is down, the WindowServer lists the pane's window in front of the workspace.
        controller.updateManagedWindowDrag(using: [windowSample(), workspaceSample()], mouseButtonDown: true)
        if !revealsPane() {
            failures.append("pressing the auto-hidden tab bar grayed out the pane beneath it")
        }
        // The bar's column menu splits the workspace; its menu tracking takes the release, so the next press finishes.
        controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        controller.windowsChangedOutsideWorkspace(model.windows[0].element, mouseButtonDown: false)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        controller.finishManagedWindowDrag()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        if controller.window.frame != start || controller.session.cells.count != 2 || !revealsPane() {
            failures.append(
                "splitting from the auto-hidden tab bar was taken for a resize of the window behind it: "
                    + "workspace \(start) -> \(controller.window.frame), panes \(controller.session.cells.count)"
            )
        }

        controller.session.setGrid(.single)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        press.begin(at: NSPoint(x: start.midX, y: start.midY), reachedWindowDock: false, controllers: [controller])
        if !controller.isTrackingManagedWindowDrag {
            failures.append("pressing a pane's window did not start following it")
        }
        controller.finishManagedWindowDrag()
        controller.setAutoHideTabs(false)
        return failures
    }

    static func runManagedWindowMinimizeFollowChecks() -> [String] {
        let model = Model(windowCount: 2)
        let controller = WorkspaceController(name: "Minimize follow \(UUID())", access: access(for: model))
        controller.managedWindowMoveAction = .follow
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        controller.session.add(model.windows.map {
            WindowCandidate(element: $0.element, application: .current, title: "Minimize follow")
        })
        controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        controller.window.setFrame(NSRect(x: 160, y: 160, width: 900, height: 600), display: true)
        controller.window.orderFrontRegardless()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        func pump(_ seconds: TimeInterval, until condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition(), Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
        }
        let visible = controller.session.cells.compactMap { $0 }
        guard visible.count == 2,
              let shown = controller.session.managedByID[visible[0]].flatMap({
                  try? model.index(of: $0.candidate.element)
              })
        else { return ["minimize-follow fixture did not show two panes"] }
        let other = 1 - shown
        var failures: [String] = []

        model.windows[shown].minimized = true
        controller.windowsChangedOutsideWorkspace(model.windows[shown].element)
        pump(3) { controller.window.isMiniaturized && model.windows[other].minimized }
        if !controller.window.isMiniaturized || !controller.suspended {
            failures.append("minimizing a shown window did not minimize its workspace")
        }
        if !model.windows[other].minimized {
            failures.append("minimizing a shown window left the workspace's other window on screen")
        }
        if !model.windows[shown].minimized {
            failures.append("minimizing a shown window put it back into its pane")
        }

        model.windows[shown].minimized = false
        controller.windowRestoredOutsideWorkspace(model.windows[shown].element)
        pump(3) { !controller.window.isMiniaturized && !controller.suspended && !model.windows[other].minimized }
        if controller.window.isMiniaturized || controller.suspended {
            failures.append("restoring a minimized window did not restore its workspace")
        }
        if model.windows[other].minimized {
            failures.append("restoring a minimized window left the workspace's other window minimized")
        }
        return failures
    }

    /// Activation refits normal windows; full-screen windows only return when enabled.
    static func runActivationRefitChecks() -> [String] {
        let model = Model(windowCount: 2)
        let controller = WorkspaceController(name: "Activation refit", access: access(for: model))
        let window = controller.window
        defer {
            controller.quitting = true
            window.orderOut(nil)
        }
        func settle(_ seconds: TimeInterval = 0.5, until condition: () -> Bool = { false }) {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition(), Date() < deadline {
                if let event = NSApp.nextEvent(
                    matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true
                )
                {
                    NSApp.sendEvent(event)
                }
            }
        }
        window.setFrame(NSRect(x: 160, y: 180, width: 900, height: 600), display: true)
        controller.session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        controller.session.add(
            model.windows.map {
                WindowCandidate(element: $0.element, application: .current, title: "Refit probe")
            }
        )
        controller.bringToFront()
        settle()
        guard NSApp.isActive, window.isKeyWindow else {
            return ["activation refit fixture did not become active and key"]
        }
        let fitted = model.windows.map(\.frame)
        let grid = controller.session.gridSize
        let activation = WorkspaceActivation(controllers: { [controller] })
        activation.latestClick = { nil }
        func raised(_ index: Int? = nil) -> Bool {
            model.operations.contains { operation in
                if case .raise(let raised) = operation { return index.map { $0 == raised } ?? true }
                return false
            }
        }
        var failures: [String] = []

        model.windows[0].frame = CGRect(x: 0, y: 25, width: 1440, height: 875)
        model.operations.removeAll()
        activation.applicationDidBecomeActive()
        settle { raised(0) }
        if model.windows[0].frame != fitted[0] {
            failures.append(
                "a window maximized while another app was active stayed maximized when WindowDock became active: \(model.windows[0].frame)"
            )
        }
        if model.operations.contains(.resize(1)) || model.operations.contains(.move(1)) {
            failures.append("activation moved a window that had stayed in its pane")
        }

        model.windows[1].fullScreen = true
        model.windows[1].frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        model.windows[0].frame = fitted[0].offsetBy(dx: 30, dy: 20)
        model.operations.removeAll()
        activation.applicationDidBecomeActive()
        settle(0.5)
        if !model.fullScreenExits.isEmpty || raised(1)
            || model.operations.contains(.resize(1)) || model.operations.contains(.move(1))
            || controller.session.gridSize != grid
        {
            failures.append("activation changed a full-screen window or its pane layout without opting in")
        }
        if model.windows[0].frame != fitted[0] {
            failures.append("preserving full screen prevented another pane's maximized window from returning")
        }
        model.focusedWindows.removeAll()
        controller.scheduleSelectedWindowRaise(activate: true)
        settle(0.4)
        if model.focusedWindows.contains(1) {
            failures.append("activating the workspace focused a full-screen window in another Space without opting in")
        }
        model.fullScreenExits.removeAll()
        model.operations.removeAll()
        controller.returnsFullScreenWindows = true
        activation.applicationDidBecomeActive()
        settle(0.4)
        if model.fullScreenExits != [1] {
            failures.append("activation did not take a full-screen window out of full screen: \(model.fullScreenExits)")
        }
        if raised() {
            // Raising a full-screen window switches to its Space instead of showing it in its pane.
            failures.append("activation raised windows before the full-screen window had left full screen")
        }
        model.windows[1].fullScreen = false
        model.windows[1].frame = fitted[1].offsetBy(dx: 0, dy: 40)
        settle(2) { raised(1) }
        if model.windows[1].frame != fitted[1] || controller.session.gridSize != grid {
            failures.append(
                "a window that left full screen was not fitted back into its pane: "
                    +
                    "\(model.windows[1].frame), grid \(controller.session.gridSize.columns)×\(controller.session.gridSize.rows)"
            )
        }
        if !raised(1) {
            failures.append("the workspace's windows were not raised once the window had left full screen")
        }
        return failures
    }

    /// In follow mode, a real window zoomed by its app maximizes its workspace and keeps the maximized size, also when
    /// a press on the window, such as a title-bar double-click, starts following it before or during the zoom, and
    /// when the window just came back from another desktop or full screen.
    static func runWindowEventFollowChecks() -> [String] {
        followZoomChecks(press: nil) + followZoomChecks(press: .releasedBeforeZoom)
            + followZoomChecks(press: .releasedDuringZoom) + followZoomChecks(press: nil, returnedFromOtherSpace: true)
            + followZoomChecks(press: .releasedBeforeZoom, displacedScreenSized: true)
    }

    /// Records whether a zoomed window shrank back towards its pane after it had grown.
    private final class ZoomedWidthSampler: @unchecked Sendable {
        private let element: AXUIElement
        private let fittedWidth: CGFloat
        private let lock = NSLock()
        private var running = true
        private var peakWidth: CGFloat = 0
        private var shrunk: CGRect?
        private let done = DispatchSemaphore(value: 0)

        init(element: AXUIElement, fittedWidth: CGFloat) {
            self.element = element
            self.fittedWidth = fittedWidth
        }

        func start() {
            Thread.detachNewThread { [self] in
                while lock.withLock({ running }) {
                    if let current = try? WindowAccess.frame(element) {
                        lock.withLock {
                            peakWidth = max(peakWidth, current.width)
                            if shrunk == nil, peakWidth > fittedWidth + 200,
                               current.width < (fittedWidth + peakWidth) / 2
                            { shrunk = current }
                        }
                    }
                    Thread.sleep(forTimeInterval: 0.005)
                }
                done.signal()
            }
        }

        func stop() -> (CGFloat, CGRect?) {
            lock.withLock { running = false }
            done.wait()
            return lock.withLock { (peakWidth, shrunk) }
        }
    }

    private enum FollowZoomPress: String {
        case releasedBeforeZoom = "released before the zoom"
        case releasedDuringZoom = "released during the zoom"
    }

    private static func followZoomChecks(
        press: FollowZoomPress?, returnedFromOtherSpace: Bool = false, displacedScreenSized: Bool = false
    ) -> [String] {
        let label = (press.map { "after a press \($0.rawValue)" } ?? "without a press")
            + (returnedFromOtherSpace ? " after returning from another desktop" : "")
            + (displacedScreenSized ? " from a displaced screen-sized workspace" : "")
        let helper: ActivationHelperProcess
        switch ActivationHelperProcess.launch(resizable: true) {
        case .success(let launched): helper = launched
        case .failure(let failure): return [failure.message]
        }
        defer { helper.terminate() }
        func helperWindow() -> AXUIElement? {
            guard let application = NSRunningApplication(processIdentifier: helper.pid) else { return nil }
            return WindowAccess.windowElements(application)?.first {
                WindowAccess.windowID(of: $0) == CGWindowID(helper.windows[0])
            }
        }
        var helperElement = helperWindow()
        let lookupDeadline = Date().addingTimeInterval(3)
        while helperElement == nil, Date() < lookupDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            helperElement = helperWindow()
        }
        guard let element = helperElement, let application = NSRunningApplication(processIdentifier: helper.pid)
        else { return ["could not find the follow-zoom helper window"] }
        let controller = WorkspaceController(name: "Follow zoom")
        controller.managedWindowMoveAction = .follow
        let window = controller.window
        defer {
            controller.quitting = true
            window.orderOut(nil)
        }
        func settle(_ seconds: TimeInterval, until condition: () -> Bool = { false }) {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition(), Date() < deadline {
                if let event = NSApp.nextEvent(
                    matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true
                )
                {
                    NSApp.sendEvent(event)
                }
            }
        }
        guard let screen = window.screen ?? NSScreen.main, let primary = NSScreen.screens.first else {
            return ["follow-zoom fixture could not find its screen"]
        }
        if displacedScreenSized {
            // The window already filled the screen before it was registered, so that frame is in its recent history.
            controller.setAutoHideTabs(true)
            let filled = WindowGeometry.accessibilityRect(
                from: screen.visibleFrame, primaryScreenTop: primary.frame.maxY
            )
            do {
                try WindowAccess.setFrame(element, filled)
                guard try WindowAccess.frame(element) == filled else { return ["could not fill the zoom fixture"] }
            } catch {
                return ["could not fill the zoom fixture: \(error)"]
            }
            window.setFrame(screen.visibleFrame, display: true)
        } else {
            window.setFrame(NSRect(x: 160, y: 180, width: 900, height: 600), display: true)
        }
        window.orderFrontRegardless()
        controller.session.add(WindowCandidate(element: element, application: application, title: "Zoom probe"))
        settle(1)
        if displacedScreenSized {
            let displaced = screen.visibleFrame.offsetBy(dx: -21, dy: -120)
            window.setWorkspaceFrame(displaced)
            settle(0.5)
            guard window.frame == displaced else {
                return ["follow-zoom fixture did not stay at \(displaced): \(window.frame)"]
            }
        }
        guard let fitted = try? WindowAccess.frame(element), fitted.width > 600
        else { return ["follow-zoom fixture did not fit the helper window into its pane"] }
        let start = window.frame
        func maximized() -> Bool {
            WindowGeometry.fits(window.frame, requested: screen.visibleFrame, tolerance: 1)
        }
        if returnedFromOtherSpace {
            guard let id = controller.session.windows.first?.id else {
                return ["follow-zoom fixture \(label) lost its window"]
            }
            // The return is noticed by a check other than the periodic one, e.g. when the window gains focus.
            controller.session.assumeOnOtherSpace(id)
            controller.session.refreshSpacePlacement(force: true)
            settle(1)
            guard !controller.session.windowsOnOtherSpaces.contains(id) else {
                return ["follow-zoom fixture \(label) still takes its window for one on another desktop"]
            }
        }
        if let press {
            helper.send("raise 0")
            settle(0.4)
            let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
            let titleBar = NSPoint(x: fitted.midX, y: primaryTop - (fitted.minY + 12))
            ManagedWindowPress().begin(at: titleBar, reachedWindowDock: false, controllers: [controller])
            guard controller.isTrackingManagedWindowDrag else {
                return ["follow-zoom fixture \(label): the press did not start following the window"]
            }
            if press == .releasedBeforeZoom {
                settle(0.05)
                controller.finishManagedWindowDrag()
            }
        }
        // The zoomed window must not be put back into its old pane while the workspace grows to the screen. The
        // workspace's zoom animation blocks the main thread, so its frames are sampled on another one.
        let sampler = ZoomedWidthSampler(element: element, fittedWidth: fitted.width)
        sampler.start()
        helper.send("zoom 0")
        if press == .releasedDuringZoom {
            settle(0.08)
            controller.finishManagedWindowDrag()
        }
        settle(4) { maximized() }
        settle(1.5)
        let (peakWidth, shrunk) = sampler.stop()
        var failures: [String] = []
        if let shrunk {
            failures.append(
                "zooming a window in follow mode \(label) put it back to \(shrunk) after it reached width "
                    + "\(peakWidth) before maximizing its workspace"
            )
        }
        let frame = try? WindowAccess.frame(element)
        if !maximized() {
            failures.append(
                "zooming a window in follow mode \(label) did not maximize its workspace: \(window.frame), started at "
                    + "\(start); window \(String(describing: frame)), fitted \(fitted)"
            )
        } else if let chrome = window.contentView as? WorkspaceChromeView, let pane = chrome.gridAreas.first,
                  let frame {
            let expected = WindowGeometry.accessibilityRect(
                from: window.convertToScreen(pane.convert(pane.bounds, to: nil)), primaryScreenTop: primary.frame.maxY
            )
            if !WindowGeometry.fits(frame, requested: expected, tolerance: 1) {
                failures.append("zooming a window in follow mode \(label) left it at \(frame), expected \(expected)")
            }
        } else {
            failures.append("follow-zoom fixture \(label) lost the helper window or its pane")
        }
        return failures
    }

    /// A real window zoomed or minimized by its app, without a mouse drag, returns to its pane on its own.
    static func runWindowEventRefitChecks() -> [String] {
        let helper: ActivationHelperProcess
        switch ActivationHelperProcess.launch(resizable: true) {
        case .success(let launched): helper = launched
        case .failure(let failure): return [failure.message]
        }
        defer { helper.terminate() }
        // A just-launched helper can take a moment to answer accessibility requests, e.g. while the system is busy.
        func helperWindow() -> AXUIElement? {
            guard let application = NSRunningApplication(processIdentifier: helper.pid) else { return nil }
            return WindowAccess.windowElements(application)?.first {
                WindowAccess.windowID(of: $0) == CGWindowID(helper.windows[0])
            }
        }
        var helperElement = helperWindow()
        let lookupDeadline = Date().addingTimeInterval(3)
        while helperElement == nil, Date() < lookupDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            helperElement = helperWindow()
        }
        guard let element = helperElement, let application = NSRunningApplication(processIdentifier: helper.pid)
        else { return ["could not find the window-event helper window"] }
        let controller = WorkspaceController(name: "Window events")
        let window = controller.window
        defer {
            controller.quitting = true
            window.orderOut(nil)
        }
        func settle(_ seconds: TimeInterval, until condition: () -> Bool = { false }) {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition(), Date() < deadline {
                if let event = NSApp.nextEvent(
                    matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true
                )
                {
                    NSApp.sendEvent(event)
                }
            }
        }
        window.setFrame(NSRect(x: 160, y: 180, width: 900, height: 600), display: true)
        window.orderFrontRegardless()
        controller.session.add(WindowCandidate(element: element, application: application, title: "Event probe"))
        settle(1)
        guard let fitted = try? WindowAccess.frame(element), fitted.width > 600 else {
            return ["window-event fixture did not fit the helper window into its pane"]
        }
        func inPane() -> Bool {
            guard (try? WindowAccess.isMinimized(element)) == false, let frame = try? WindowAccess.frame(element)
            else { return false }
            return WindowGeometry.fits(frame, requested: fitted, tolerance: 1)
        }
        var failures: [String] = []

        helper.send("zoom 0")
        var zoomed = false
        settle(3) {
            if !inPane() { zoomed = true }
            return zoomed && inPane()
        }
        if !zoomed {
            failures.append("the helper window did not zoom")
        } else if !inPane() {
            failures.append(
                "a window zoomed by its app stayed maximized instead of returning to its pane: "
                    + "\(String(describing: try? WindowAccess.frame(element)))"
            )
        }

        helper.send("minimize 0")
        var minimized = false
        settle(4) {
            if (try? WindowAccess.isMinimized(element)) == true { minimized = true }
            return minimized && inPane()
        }
        if !minimized {
            failures.append("the helper window did not minimize")
        } else if !inPane() {
            failures.append(
                "a window minimized by its app stayed out of its pane (minimized: "
                    + "\(String(describing: try? WindowAccess.isMinimized(element))))"
            )
        }

        settle(0.5)
        helper.send("fullscreen 0")
        var fullScreen = false
        settle(3) {
            if WindowAccess.isFullScreen(element) { fullScreen = true }
            return false
        }
        if !fullScreen {
            failures.append("the helper window did not enter full screen")
        } else if !WindowAccess.isFullScreen(element) {
            failures.append("a real full-screen window returned to its pane without opting in")
        } else {
            do {
                let id = CGWindowID(helper.windows[0])
                let snapshot = try WindowAccess.spaceSnapshot(for: [id])
                if snapshot.windows[id]?.isDisjoint(with: snapshot.shownFullScreenSpaces) != false {
                    failures.append("the helper's full-screen Space was not distinguished from a desktop")
                }
            } catch {
                failures.append("could not check the helper's full-screen Space: \(error.localizedDescription)")
            }
        }
        controller.returnsFullScreenWindows = true
        controller.windowsChangedOutsideWorkspace()
        settle(10) { !WindowAccess.isFullScreen(element) && inPane() }
        if WindowAccess.isFullScreen(element) || !inPane() {
            failures.append(
                "a window made full screen by its app did not return to its pane (full screen: "
                    +
                    "\(WindowAccess.isFullScreen(element)), frame: \(String(describing: try? WindowAccess.frame(element))))"
            )
        }

        // AXFullScreen clears before AppKit finishes the transition and accepts another window action.
        settle(1)
        controller.returnsDisplacedWindows = false
        helper.send("minimize 0")
        var minimizedWhileDisabled = false
        settle(1.5) {
            if (try? WindowAccess.isMinimized(element)) == true { minimizedWhileDisabled = true }
            return false
        }
        if !minimizedWhileDisabled {
            failures.append("the helper window did not minimize for the disabled-setting check")
        } else if (try? WindowAccess.isMinimized(element)) != true {
            failures.append("automatic return unminimized a window while the setting was disabled")
        }
        do {
            _ = try WindowAccess.minimize(element, false)
            try WindowAccess.setFrame(element, fitted.offsetBy(dx: 30, dy: 20))
        } catch {
            return failures + ["could not move the helper window: \(error.localizedDescription)"]
        }
        settle(0.6)
        if inPane() {
            failures.append("automatic return moved a window while the setting was disabled")
        }
        controller.returnsDisplacedWindows = true
        controller.windowsChangedOutsideWorkspace()
        settle(2, until: inPane)

        controller.applicationDidHide()
        settle(1)
        if (try? WindowAccess.isMinimized(element)) != true {
            failures.append("automatic return undid the workspace's own minimization")
        }
        controller.applicationDidUnhide()
        settle(2, until: inPane)
        if !inPane() { failures.append("a suspended workspace did not restore its managed window on resume") }

        guard let managed = controller.session.windows.first else {
            return failures + ["the window-event fixture lost its registered window"]
        }
        controller.windowsChangedOutsideWorkspace()
        controller.session.remove(managed.id, closeWindow: false)
        settle(0.8)
        if let frame = try? WindowAccess.frame(element),
           !WindowGeometry.fits(frame, requested: managed.originalFrame, tolerance: 1) {
            failures.append("a queued automatic return moved a released window back into its old pane")
        }
        return failures
    }

    static func runWindowEventReturnPolicyChecks() -> [String] {
        let model = Model(windowCount: 1)
        let controller = WorkspaceController(name: "Automatic return policy", access: access(for: model))
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        controller.session.add(
            WindowCandidate(element: model.windows[0].element, application: .current, title: "Return policy")
        )
        let fitted = model.windows[0].frame
        func settle(_ seconds: TimeInterval = 0.4) {
            RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        }
        var failures: [String] = []
        model.windows[0].fullScreen = true
        model.windows[0].frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        model.operations.removeAll()
        controller.windowsChangedOutsideWorkspace()
        settle()
        if !model.fullScreenExits.isEmpty || !model.operations.isEmpty {
            failures.append("automatic return changed a full-screen window without opting in")
        }
        model.fullScreenExits.removeAll()
        controller.returnsFullScreenWindows = true
        controller.windowsChangedOutsideWorkspace()
        settle()
        if model.fullScreenExits.isEmpty {
            failures.append("automatic return did not request leaving full screen")
        }
        controller.returnsDisplacedWindows = false
        model.windows[0].fullScreen = false
        model.windows[0].frame = fitted.offsetBy(dx: 80, dy: 40)
        model.operations.removeAll()
        settle()
        if !model.operations.isEmpty {
            failures.append("a pending full-screen return changed the window after the setting was disabled")
        }
        controller.returnsDisplacedWindows = true
        model.windows[0].fullScreen = true
        controller.windowsChangedOutsideWorkspace()
        settle()
        let exitRequests = model.fullScreenExits.count
        controller.returnsFullScreenWindows = false
        model.operations.removeAll()
        settle(1.3)
        if model.fullScreenExits.count != exitRequests || !model.operations.isEmpty {
            failures.append("disabling full-screen return did not cancel its pending retries")
        }
        model.windows[0].fullScreen = false
        model.onMove = { controller.windowsChangedOutsideWorkspace() }
        model.onSetFrame = { _, _ in controller.windowsChangedOutsideWorkspace() }
        for _ in 0 ..< 5 {
            model.windows[0].frame = fitted.offsetBy(dx: 80, dy: 40)
            controller.windowsChangedOutsideWorkspace()
            settle()
            if model.windows[0].frame != fitted {
                failures.append("repeated window moves stopped returning to the pane")
                break
            }
        }
        model.operations.removeAll()
        settle(0.8)
        if !model.operations.isEmpty {
            failures.append("notifications from automatic return repeatedly moved or raised an aligned window")
        }
        model.onMove = nil
        model.onSetFrame = nil
        return failures
    }

    /// A window closed outside WindowDock stays registered until pruning confirms it. Meanwhile, syncing must not
    /// toggle the notice so that each sync queues more syncs, which kept moving the other windows, e.g. Chrome's while
    /// it played a video, and kept the busy app from confirming the close.
    static func runClosedWindowSyncChecks() -> [String] {
        let model = Model(windowCount: 2)
        let controller = WorkspaceController(name: "Closed window \(UUID())", access: access(for: model))
        defer {
            controller.quitting = true
            controller.window.orderOut(nil)
        }
        controller.window.setFrame(NSRect(x: 160, y: 160, width: 900, height: 600), display: false)
        controller.window.orderFrontRegardless()
        for index in 0 ..< 2 {
            controller.session.add(
                WindowCandidate(element: model.windows[index].element, application: .current, title: "Closed \(index)")
            )
        }
        func settle(_ seconds: TimeInterval) {
            RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        }
        func shownErrors() -> [String] {
            let notice = (controller.window.contentView as? WorkspaceChromeView)?.currentNoticeText
            return notice.map { $0.contains("-25202") ? [$0] : [] } ?? []
        }
        // The closed window is another tab, behind the one shown.
        controller.session.select(controller.session.windows[0].id)
        settle(0.5)
        var failures: [String] = []
        model.closedWindows.insert(1)
        model.closedFrameReads = 0
        model.operations.removeAll()
        // The app's notification for the closing window starts an automatic return.
        controller.windowsChangedOutsideWorkspace()
        settle(1)
        let moves = model.operations.filter { $0 == .resize(0) || $0 == .move(0) }.count
        if model.closedFrameReads > 2 || moves > 2 {
            failures.append(
                "a closed window kept the workspace resyncing (\(model.closedFrameReads) reads, \(moves) moves)"
            )
        }
        if !shownErrors().isEmpty {
            failures.append("a closed window showed an Accessibility error before it was pruned")
        }
        controller.session.pruneClosedWindows()
        controller.session.pruneClosedWindows()
        settle(0.3)
        if controller.session.windows.map(\.candidate.element).contains(where: {
            CFEqual($0, model.windows[1].element)
        }) {
            failures.append("pruning did not remove the closed window")
        }
        return failures
    }

    private static func runCloseOnReleaseChecks() -> [String] {
        var failures: [String] = []
        let (session, model) = fixture()
        let ids = session.windows.map(\.id)
        model.listedWindows = [0, 1, 2, 3]
        model.onClose = { index in
            if index == 0 { model.probeErrors[0] = .invalidUIElement }
            if index == 2 { throw InjectedFailure() }
        }
        session.remove(ids[1], closeWindow: true)
        if session.closesWindowsOnRelease { failures.append("a one-off close enabled the default close setting") }
        session.pruneClosedWindows()
        session.pruneClosedWindows()
        if session.windows.map(\.id) != ids || model.closeRequests != [1] {
            failures.append("a window awaiting a save decision was detached or asked to close again")
        }
        session.closesWindowsOnRelease = true
        if session.remove(ids[2]) || session.windows.map(\.id) != ids || model.notices.last?.needsAttention != true {
            failures.append("a rejected close did not report an error and keep the tab")
        }
        session.remove(ids[0])
        if session.windows.map(\.id) != [ids[1], ids[2]] || model.windows[0].frame == model.windows[0].originalFrame {
            failures.append("an immediately closed tab was not removed without restoring its frame")
        }
        // The app keeps an AX element alive after closing its window and has another, unmanaged window.
        model.listedWindows = [2, 3]
        session.pruneClosedWindows()
        session.pruneClosedWindows()
        if session.windows.map(\.id) != [ids[2]] {
            failures.append("the closed window's tab was kept or another window was removed")
        }
        let (other, _) = fixture(registering: [], sharedModel: model)
        session.transferWindow(ids[2], to: other)
        other.closesWindowsOnRelease = true
        if !other.restoreAll().isEmpty { failures.append("workspace restoration failed with close mode enabled") }
        other.remove(ids[2], closeWindow: false)
        if !other.closesWindowsOnRelease { failures.append("a one-off release disabled the default close setting") }
        if !other.windows.isEmpty || model.closeRequests != [1, 2, 0] || model.windows[2].frame != model.windows[2]
            .originalFrame {
            failures.append("transferring, restoring, or explicitly releasing a tab sent a close request")
        }
        return failures
    }

    static func runExternalFocusChecks() -> [String] {
        var failures: [String] = []
        let (single, singleModel) = fixture()
        let singleIDs = single.windows.map(\.id)
        singleModel.operations.removeAll()
        single.observeFocusedWindow(singleModel.windows[1].element)
        if single.selectedID != singleIDs[1] || singleModel.operations.isEmpty == false
            || !singleModel.focusedWindows.isEmpty || Set(singleModel.paneFrames.keys) != [singleIDs[1]]
        {
            failures.append("external focus did not select a single-pane tab without activating other windows")
        }

        let (split, splitModel) = fixture()
        let splitIDs = split.windows.map(\.id)
        split.setSplit(true)
        split.setPanePinned(true, at: 0)
        splitModel.operations.removeAll()
        split.observeFocusedWindow(splitModel.windows[1].element)
        if split.primaryID != splitIDs[2] || split.secondaryID != splitIDs[1] || split.selectedID != splitIDs[1]
            || split.tabSwitchCell != 1 || splitModel.operations.contains(.raise(1))
            || splitModel.operations.contains(.raise(2)) || splitModel.operations.contains(.raise(0))
            || splitModel.windows[1].frame != splitModel.rightTarget
        {
            failures.append("external focus did not move only the focused tab into the unpinned pane")
        }
        split.observeFocusedWindow(splitModel.windows[2].element)
        if split.selectedID != splitIDs[2] || split.tabSwitchCell != 1 {
            failures.append("external focus in a pinned pane changed the unpinned-pane switch target")
        }
        split.setPanePinned(true, at: 1)
        let beforeAllPinnedFocus = split.cells
        split.observeFocusedWindow(splitModel.windows[0].element)
        if split.cells != beforeAllPinnedFocus || !splitModel.focusedWindows.isEmpty
            || splitModel.operations.contains(.raise(1)) || splitModel.operations.contains(.raise(2))
            || splitModel.operations.contains(.raise(0))
        {
            failures.append("external focus replaced a pane when every pane was pinned or activated managed windows")
        }
        failures += checkExternalFocusTabBarReveal()
        return failures
    }

    private static func checkExternalFocusTabBarReveal() -> [String] {
        let model = Model()
        let controller = WorkspaceController(name: "External focus tab bar", access: access(for: model))
        defer { controller.finishClosing() }
        controller.window.orderFrontRegardless()
        controller.session.add(model.windows.prefix(2).map {
            WindowCandidate(element: $0.element, application: .current, title: "Focus tab")
        })
        controller.setAutoHideTabs(true)
        guard let chrome = controller.window.contentView as? WorkspaceChromeView,
              let panel = chrome.autoHiddenToolbarPanel, !panel.isVisible
        else { return ["external focus fixture did not start with a hidden tab bar"] }
        let key = NSApp.keyWindow
        controller.followFocusedWindow(model.windows[0].element)
        guard controller.session.selectedID == controller.session.tabIDs.first, panel.isVisible,
              !panel.isKeyWindow, NSApp.keyWindow === key, model.focusedWindows.isEmpty
        else { return ["switching tabs by external focus did not reveal the tab bar without taking focus"] }
        let outside = NSPoint(x: controller.window.frame.maxX + 80, y: controller.window.frame.midY)
        let now = ProcessInfo.processInfo.systemUptime
        controller.updateAutoHiddenTabBar(at: outside, now: now + 1)
        guard panel.isVisible else { return ["external focus did not keep the tab bar visible briefly"] }
        controller.updateAutoHiddenTabBar(at: outside, now: now + 2)
        guard !panel.isVisible else { return ["the tab bar stayed visible after an external tab switch"] }
        controller.followFocusedWindow(model.windows[0].element)
        controller.followFocusedWindow(model.windows[2].element)
        guard !panel.isVisible else { return ["unchanged or unmanaged focus revealed the tab bar"] }
        controller.window.orderOut(nil)
        controller.followFocusedWindow(model.windows[1].element)
        guard !panel.isVisible else { return ["external focus revealed the tab bar of a hidden workspace"] }

        controller.window.orderFrontRegardless()
        controller.session.setSplit(true)
        guard let otherPane = controller.session.cellIndex(for: controller.session.tabIDs[0])
        else { return ["external focus fixture did not split the two tabs"] }
        chrome.onActivateCell?(otherPane)
        guard panel.isVisible else { return ["clicking the other pane did not reveal its newly selected tab"] }
        controller.updateAutoHiddenTabBar(at: outside, now: ProcessInfo.processInfo.systemUptime + 2)
        guard controller.session.combineVisiblePanes() != nil else { return ["could not combine the two panes"] }
        controller.followFocusedWindow(model.windows[1].element)
        return panel.isVisible ? ["focus within the same combined tab revealed the tab bar"] : []
    }

    static func runNewTabChecks() -> [String] {
        var failures: [String] = []
        let suite = "WindowDock.NewTabInsertionSmoke.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            return ["new tab insertion fixture could not create isolated defaults"]
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = NewTabInsertionSettings(defaults: defaults)
        guard settings.position == .end else { return ["new tab insertion position did not default to the end"] }
        settings.setPosition(.afterSelected)
        guard settings.position == .afterSelected else {
            return ["new tab insertion position did not load the saved position"]
        }
        defaults.set("invalid", forKey: "newTabInsertionPosition")
        guard settings.position == .end else {
            return ["new tab insertion position did not reject an invalid value"]
        }

        let (positionedSession, positionedModel) = fixture(registering: [0, 1])
        positionedSession.newTabInsertionPosition = .afterSelected
        let selectedBeforeAdd = positionedSession.selectedID
        positionedSession.newTab()
        guard let blank = positionedSession.selectedID,
              let selectedIndex = selectedBeforeAdd.flatMap(positionedSession.tabIDs.firstIndex(of:)),
              positionedSession.tabIDs.index(after: selectedIndex) < positionedSession.tabIDs.endIndex,
              positionedSession.tabIDs[positionedSession.tabIDs.index(after: selectedIndex)] == blank
        else { return ["new blank tab was not placed after the selected tab"] }
        let addedCandidates = [
            WindowCandidate(element: positionedModel.windows[2].element, application: .current, title: "Added 1"),
            WindowCandidate(element: positionedModel.windows[3].element, application: .current, title: "Added 2"),
        ]
        positionedSession.add(addedCandidates)
        let insertedWindowIDs = addedCandidates.compactMap { candidate in
            positionedSession.windows.first(where: { $0.candidate.isSameWindow(as: candidate) })?.id
        }
        guard insertedWindowIDs.count == addedCandidates.count,
              let blankIndex = positionedSession.tabIDs.firstIndex(of: blank),
              positionedSession.tabIDs.suffix(from: positionedSession.tabIDs.index(after: blankIndex))
                  .prefix(addedCandidates.count).elementsEqual(insertedWindowIDs)
        else { return ["manually added windows were not placed after the selected tab in selection order"] }

        let (groupedSession, _) = fixture(registering: [0, 1, 2])
        groupedSession.setSplit(true)
        let groupedIDs = groupedSession.cells.compactMap { $0 }
        guard groupedSession.combineVisiblePanes() != nil else { return ["could not create tab group for insertion"] }
        groupedSession.newTabInsertionPosition = .afterSelected
        groupedSession.newTab()
        guard let groupedBlank = groupedSession.selectedID,
              let groupEnd = groupedIDs.compactMap(groupedSession.tabIDs.firstIndex(of:)).max().map({
                  groupedSession.tabIDs.index(after: $0)
              }),
              groupedSession.tabIDs.firstIndex(of: groupedBlank) == groupEnd
        else { return ["new tab was not placed after the active combined tab"] }

        let (session, model) = fixture(registering: [0, 1])
        let original = session.tabIDs
        session.setSplit(true)
        let pinned = session.cells[0]
        session.setPanePinned(true, at: 0)
        session.newTab()
        guard let blank = session.selectedID, session.isStartPage(blank),
              session.tabIDs == original + [blank], session.cells == [pinned, blank],
              model.paneFrames[blank] == nil else { return ["new tab didn't preserve the pinned pane"] }
        session.newTab()
        guard let other = session.selectedID, other != blank else { return ["+ reused the existing blank tab"] }
        session.cycle(-1)
        guard session.selectedID == blank else { return ["couldn't cycle between start pages"] }
        session.reorderWindows([other, blank] + original)
        let candidate = WindowCandidate(element: model.windows[2].element, application: .current, title: "Chosen")
        var added = 0
        session.onAddedApplication = { _ in added += 1 }
        model.failedRegistrations.insert(2)
        _ = session.fillStartPage(blank, with: [candidate])
        session.isClaimedElsewhere = { _ in true }
        model.failedRegistrations.removeAll()
        _ = session.fillStartPage(blank, with: [candidate])
        if !session.isStartPage(blank) || added != 0 { failures.append("failed/claimed window consumed start page") }
        session.isClaimedElsewhere = { _ in false }
        let extra = WindowCandidate(element: model.windows[3].element, application: .current, title: "Another")
        _ = session.fillStartPage(blank, with: [session.windows[0].candidate, candidate, extra])
        guard let extraID = session.windows.first(where: { $0.candidate.isSameWindow(as: extra) })?.id else {
            return failures + ["multi-select didn't register the other window"]
        }
        if added != 2 || session.tabIDs != [other, blank, extraID] + original || session.selectedID != blank
            || session.selected?.candidate.title != "Chosen" || session.cells != [pinned, blank] {
            failures.append("choosing a window didn't replace just the originating tab in place")
        }
        session.remove(other, closeWindow: true)
        if !model.closeRequests.isEmpty || session.tabIDs.contains(other) { failures.append("closing blank used AX") }
        let controller = WorkspaceController(name: "New tab smoke", access: access(for: model))
        defer { controller.finishClosing() }
        controller.session.onFocusStartPage = {}
        guard let chrome = controller.window.contentView as? WorkspaceChromeView
        else { return failures + ["no chrome"] }
        controller.window.orderBack(nil)
        chrome.addButton.performClick(nil)
        if controller.window.attachedSheet != nil || chrome.tabs.arrangedSubviews.count != 1
            || chrome.gridAreas[0].subviews.isEmpty {
            failures.append("+ did not create an inline page")
        }
        func checkVisiblePage(_ stage: String) {
            chrome.layoutSubtreeIfNeeded()
            controller.window.displayIfNeeded()
            let pane = chrome.gridAreas[0]
            guard let page = pane.subviews.first, page.visibleRect.width > 200, page.visibleRect.height > 150,
                  page.frame == pane.bounds else {
                failures
                    .append(
                        "\(stage): start page not filling visible pane (grid \(chrome.stage.bounds), pane \(pane.frame), page \(String(describing: pane.subviews.first?.frame)))"
                    )
                return
            }
            // Look for the first heading, not the tab label, border or permission-dependent window previews.
            let header = NSRect(x: 16, y: pane.bounds.maxY - 50, width: 174, height: 40)
            guard let rep = pane.bitmapImageRepForCachingDisplay(in: header) else {
                failures.append("\(stage): couldn't render the new-tab heading")
                return
            }
            pane.cacheDisplay(in: header, to: rep)
            var darkest: CGFloat = 1, lightest: CGFloat = 0
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
                    guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceGray),
                          color.alphaComponent > 0.9 else { continue }
                    darkest = min(darkest, color.whiteComponent)
                    lightest = max(lightest, color.whiteComponent)
                }
            }
            if lightest - darkest < 0.25 { failures.append("\(stage): new-tab heading rendered blank") }
        }
        checkVisiblePage("new tab")
        controller.window.setContentSize(NSSize(width: 780, height: 510))
        checkVisiblePage("resized tab")
        controller.session.splitPane(at: 0, axis: .horizontal)
        checkVisiblePage("split pane")
        controller.removeSelected()
        if !chrome.gridAreas[0].subviews.isEmpty { failures.append("closing tab left page mounted") }
        return failures
    }

    static func runPreviousUsedTabChecks() -> [String] {
        var failures: [String] = []
        let (session, _) = fixture()
        let ids = session.tabIDs
        session.select(ids[0])
        session.select(ids[1])
        if !session.canSelectPreviousUsedTab {
            failures.append("switching tabs did not record the previously selected tab")
        }
        session.selectPreviousUsedTab()
        if session.selectedID != ids[0] {
            failures.append("selecting the previously used tab did not restore the last selection")
        }
        session.selectPreviousUsedTab()
        if session.selectedID != ids[1] {
            failures.append("switching to the previous tab did not allow toggling back")
        }

        let (removed, _) = fixture()
        let removedIDs = removed.tabIDs
        removed.select(removedIDs[0])
        removed.select(removedIDs[1])
        _ = removed.remove(removedIDs[0])
        if removed.canSelectPreviousUsedTab {
            failures.append("a removed tab remained available as the previously used tab")
        }
        removed.selectPreviousUsedTab()
        if removed.selectedID != removedIDs[1] {
            failures.append("selecting the previous tab changed selection after its target was removed")
        }
        return failures
    }

    static func runTabSearchChecks() -> [String] {
        var failures: [String] = []
        let panel = TabSearchPanel(items: [
            WindowSearchItem(title: "Safari — WindowDock Plan", kind: .tab("Development")) {},
            WindowSearchItem(title: "Mail — Release Notes", kind: .tab("Personal")) {},
        ])
        panel.filterResults(for: "safari")
        if panel.filteredResultCount != 1 {
            failures.append("tab search did not match the app name")
        }
        panel.filterResults(for: "development")
        if panel.filteredResultCount != 1 {
            failures.append("tab search did not match the workspace name")
        }
        panel.filterResults(for: "no matching window")
        if panel.filteredResultCount != 0 {
            failures.append("tab search retained results that did not match")
        }
        panel.filterResults(for: "")
        if panel.filteredResultCount != 2 {
            failures.append("clearing tab search did not restore all results")
        }

        let (session, _) = fixture(registering: [0, 1, 2])
        let ids = session.windows.map(\.id)
        session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        session.moveWindow(ids[0], toCell: 0)
        session.moveWindow(ids[1], toCell: 1)
        guard let group = session.combineVisiblePanes() else {
            return failures + ["tab search fixture could not create a combined tab"]
        }
        let entries = WindowSearchItem.entries(for: session, workspaceName: "Grouped") { session.select($0) }
        let groupTitle = L("まとめたタブ")
        if entries.count != 4 || entries.filter({ $0.title.hasPrefix(groupTitle) }).count != 1 {
            failures.append("tab search did not add one result for a combined tab")
        }
        let groupPanel = TabSearchPanel(items: entries)
        groupPanel.filterResults(for: groupTitle)
        if groupPanel.filteredResultCount != 1 {
            failures.append("tab search could not match the combined tab result")
        }
        session.select(ids[2])
        entries.first(where: { $0.title.hasPrefix(groupTitle) })?.select()
        if session.activeGroupID != group {
            failures.append("selecting a combined tab search result did not restore its panes")
        }
        return failures
    }

    static func runTabWheelChecks() -> [String] {
        var failures: [String] = []
        var gesture = TabWheelGesture()
        if gesture.direction(deltaY: 1, phase: [], momentumPhase: []) != -1
            || gesture.direction(deltaY: -1, phase: [], momentumPhase: []) != 1
        {
            failures.append("mouse-wheel direction did not map to the expected tab cycle")
        }
        if gesture.direction(deltaY: 1, phase: .began, momentumPhase: []) != -1
            || gesture.direction(deltaY: -1, phase: .changed, momentumPhase: []) != nil
            || gesture.direction(deltaY: -1, phase: .ended, momentumPhase: []) != nil
            || gesture.direction(deltaY: -1, phase: .began, momentumPhase: []) != 1
        {
            failures.append("a trackpad scroll gesture switched more than once or failed to reset")
        }
        if gesture.direction(deltaY: 1, phase: [], momentumPhase: .changed) != nil {
            failures.append("trackpad momentum caused an extra tab switch")
        }
        // A trackpad or Magic Mouse gesture often begins without vertical movement. Every event of the gesture must be
        // kept from the tab strip, which would otherwise take over the rest of the gesture and only bounce.
        var phased = TabWheelGesture()
        let steps: [(CGFloat, NSEvent.Phase, NSEvent.Phase)] = [
            (0, .mayBegin, []), (0, .began, []), (-2, .changed, []), (-3, .changed, []), (0, .ended, []),
            (-4, [], .began), (-1, [], .changed), (0, [], .ended),
        ]
        let handled = steps.map { phased.handle(deltaY: $0.0, phase: $0.1, momentumPhase: $0.2) }
        let switchedOnce = handled.map(\.direction) == [nil, nil, 1, nil, nil, nil, nil, nil]
        if !switchedOnce || handled.contains(where: { !$0.consumed }) {
            failures.append("a scroll gesture starting without movement did not switch once and keep its events: "
                + "\(handled.map { "\($0.direction.map(String.init) ?? "-")/\($0.consumed)" })")
        }
        var wheel = TabWheelGesture()
        if wheel.handle(deltaY: 0, phase: [], momentumPhase: []).consumed {
            failures.append("a mouse wheel event without vertical movement was kept from the tab strip")
        }
        return failures
    }

    /// A mouse wheel over a tab switches tabs while every tab fits, with the tab bar embedded or auto-hidden, instead
    /// of only nudging the tab strip.
    static func runTabWheelRoutingChecks() -> [String] {
        var failures: [String] = []
        for autoHide in [false, true] {
            let host = WorkspaceWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1512, height: 949),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false
            )
            host.isReleasedWhenClosed = false
            host.isOpaque = false
            host.backgroundColor = .clear
            host.titlebarAppearsTransparent = true
            host.titleVisibility = .hidden
            let chrome = WorkspaceChromeView(frame: .zero)
            host.contentView = chrome
            if !chrome.switchesTabsOnScroll {
                failures.append("tab switching on scroll was not enabled by default")
            }
            host.orderBack(nil)
            defer {
                chrome.setAutoHideTabBar(false)
                host.close()
            }
            var cycles: [Int] = []
            chrome.onTabScroll = { cycles.append($0) }
            chrome.setGrid(WorkspaceGridSize(columns: 2, rows: 1), activeCell: 0)
            if autoHide { chrome.setAutoHideTabBar(true) }
            let tabs = chrome.setTabs((0 ..< 6).map {
                WorkspaceTabItem(id: UUID(), title: "Window \($0)", selected: $0 == 0, displayed: $0 < 2)
            })
            chrome.layoutSubtreeIfNeeded()
            tabs[2].view.window?.contentView?.layoutSubtreeIfNeeded()
            let label = autoHide ? "auto-hidden tab bar" : "tab bar"
            // Dispatch through the tab's window, as the window server does, so hit testing picks the view. An event
            // without a window reports its screen location as its window location, so place it at the window point.
            guard let tabWindow = tabs[2].view.window else { return ["the \(label) tab has no window"] }
            if autoHide { tabWindow.orderFrontRegardless() }
            let point = tabs[2].view.convert(NSPoint(x: tabs[2].view.bounds.midX, y: tabs[2].view.bounds.midY), to: nil)
            func sendWheel() -> Bool {
                guard let cgEvent = CGEvent(
                    scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0
                )
                else { return false }
                cgEvent.location = CGPoint(x: point.x, y: NSScreen.screens[0].frame.maxY - point.y)
                guard let routed = NSEvent(cgEvent: cgEvent) else { return false }
                tabWindow.sendEvent(routed)
                return true
            }
            chrome.setSwitchesTabsOnScroll(false)
            guard sendWheel() else { return ["could not route a scroll event over the \(label)"] }
            if !cycles.isEmpty {
                failures.append("scrolling over the \(label) switched tabs while disabled: \(cycles)")
            }
            chrome.setSwitchesTabsOnScroll(true)
            guard sendWheel() else { return ["could not route a scroll event over the \(label)"] }
            if cycles != [1] {
                failures.append("a wheel turn over a tab in the \(label) did not switch tabs when enabled: \(cycles)")
            }
        }
        return failures
    }

    static func runTabPreviewPanelChecks() -> [String] {
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
                  data: nil, width: 160, height: 90, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              let image = context.makeImage()
        else { return ["tab preview fixture could not create an image"] }
        let preview = WorkspaceChromeView(frame: .zero)
        preview.showTabPreview(image)
        let visible = preview.isTabPreviewVisible
        let matchesImageSize = preview.tabPreviewFrame?.size == NSSize(width: image.width, height: image.height)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame
        let contained = screen.map { $0.contains(preview.tabPreviewFrame ?? .zero) } ?? false
        preview.hideTabPreview()
        let hidden = !preview.isTabPreviewVisible
        return visible && matchesImageSize && contained && hidden
            ? [] : [
                "tab preview did not show the image without a gray margin, fit on screen, and hide "
                    + "(visible: \(visible), size: \(String(describing: preview.tabPreviewFrame?.size)), "
                    + "contained: \(contained), hidden: \(hidden))"
            ]
    }

    static func runTabPreviewHoverChecks() -> [String] {
        let suite = "WindowDock.TabPreviewSettingsSmoke.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            return ["tab preview settings fixture could not create isolated defaults"]
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        let previewSettings = TabPreviewSettings(defaults: defaults)
        guard previewSettings.seconds == TabPreviewSettings.defaultDelay else {
            return ["tab preview settings did not use the default delay"]
        }
        defaults.set(1.25, forKey: "tabPreviewDelay")
        guard previewSettings.seconds == 1.25 else {
            return ["tab preview settings did not load the saved delay"]
        }
        defaults.set(3.01, forKey: "tabPreviewDelay")
        guard previewSettings.seconds == TabPreviewSettings.defaultDelay else {
            return ["tab preview settings did not reject a delay above the supported range"]
        }

        let host = WorkspaceWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        host.level = .floating
        let chrome = WorkspaceChromeView(frame: .zero)
        host.contentView = chrome
        let id = UUID()
        guard let tab = chrome.setTabs([WorkspaceTabItem(id: id, title: "Preview", selected: true)]).first else {
            host.close()
            return ["tab preview hover fixture could not create a tab"]
        }
        defer {
            chrome.endTabDrag()
            host.orderOut(nil)
            host.close()
        }
        host.orderFrontRegardless()
        host.contentView?.layoutSubtreeIfNeeded()
        let mouse = NSEvent.mouseLocation
        let tabFrame = host.convertToScreen(tab.view.convert(tab.view.bounds, to: nil))
        host.setFrameOrigin(NSPoint(
            x: host.frame.minX + mouse.x - tabFrame.midX,
            y: host.frame.minY + mouse.y - tabFrame.midY
        ))
        host.orderFrontRegardless()
        let positionedTabFrame = host.convertToScreen(tab.view.convert(tab.view.bounds, to: nil))
        let overTab = chrome.isPointerOverTab(id)
        let outsideTab = chrome.isPointerOverTab(
            id, at: NSPoint(x: positionedTabFrame.maxX + 5, y: positionedTabFrame.midY)
        )
        var hoverEvents: [Bool] = []
        chrome.onTabHover = { _, hovering in hoverEvents.append(hovering) }
        let event = NSEvent.mouseEvent(
            with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: host.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0
        )!
        tab.view.mouseEntered(with: event)
        chrome.beginTabDrag(source: tab.select, token: "preview-hover-check")
        let dragDismissed = hoverEvents.suffix(2).elementsEqual([true, false])
        chrome.endTabDrag()
        guard overTab, !outsideTab, dragDismissed else {
            return [
                "tab preview hover tracking did not reject stale pointer state or dismiss on interaction "
                    + "(over: \(overTab), outside: \(outsideTab), drag dismissed: \(dragDismissed))"
            ]
        }
        return []
    }

    /// Hovering a tab previews its window as it is now, also after earlier previews: a resized window and a window
    /// opened later. With tabs grouped by app, one click on the icon focuses its window, and each expanded name
    /// previews its own window. Captures real windows, so it needs Screen Recording permission. Tab pointer input is
    /// injected so this check neither moves the desktop pointer nor depends on where the user leaves it.
    static func runTabPreviewCaptureChecks() async -> [String] {
        guard CGPreflightScreenCaptureAccess() else { return ["the tab preview capture check needs Screen Recording"] }
        let model = Model(windowCount: 2)
        var numbers: [Int: CGWindowID] = [:]
        var client = access(for: model)
        client.windowID = { element in (try? model.index(of: element)).flatMap { numbers[$0] } }
        let controller = WorkspaceController(name: "Tab preview capture \(UUID())", access: client)
        let window = controller.window
        var fixtures: [NSWindow] = []
        defer {
            controller.quitting = true
            window.orderOut(nil)
            for fixture in fixtures { fixture.close() }
        }
        guard let chrome = window.contentView as? WorkspaceChromeView else { return ["preview fixture has no chrome"] }
        var pointerLocation = NSPoint.zero
        chrome.tabPointerLocation = { pointerLocation }
        func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        func open(_ index: Int, size: NSSize, color: NSColor) {
            let fixture = NSWindow(
                contentRect: NSRect(origin: NSPoint(x: 60 + index * 30, y: 80), size: size),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            fixture.isReleasedWhenClosed = false
            fixture.backgroundColor = color
            fixture.orderFrontRegardless()
            fixtures.append(fixture)
            numbers[index] = CGWindowID(fixture.windowNumber)
            controller.session.add(
                WindowCandidate(element: model.windows[index].element, application: .current, title: "Preview \(index)")
            )
        }
        var unplacedTabs: [Int] = []
        /// The size of the preview shown while the pointer is over the window's tab, or nil without one. Hovers up to
        /// three times, since the tabs' native tracking areas can end a hover before its preview appears.
        func previewSize(_ index: Int) async -> NSSize? {
            guard let id = controller.session.windows.first(where: {
                CFEqual($0.candidate.element, model.windows[index].element)
            })?.id else {
                unplacedTabs.append(index)
                return nil
            }
            var placed = false
            for _ in 0 ..< 3 {
                chrome.layoutSubtreeIfNeeded()
                for view in chrome.tabs.arrangedSubviews {
                    let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
                    guard chrome.isPointerOverTab(id, at: NSPoint(x: frame.midX, y: frame.midY)) else { continue }
                    pointerLocation = NSPoint(x: frame.midX, y: frame.midY)
                    break
                }
                guard chrome.isPointerOverTab(id) else { continue }
                placed = true
                // Let the native tracking areas settle before requesting the preview.
                await pause(0.3)
                chrome.onTabHover?(id, true)
                for _ in 0 ..< 60 where !chrome.isTabPreviewVisible { await pause(0.05) }
                let size = chrome.isTabPreviewVisible ? chrome.tabPreviewFrame?.size : nil
                chrome.onTabHover?(id, false)
                if size != nil { return size }
            }
            if !placed { unplacedTabs.append(index) }
            return nil
        }
        func matches(_ size: NSSize?, _ expected: NSSize) -> Bool {
            guard let size else { return false }
            return abs(size.width - expected.width) <= 1 && abs(size.height - expected.height) <= 1
        }

        controller.setTabHoverPreviewDelay(0)
        window.setFrame(NSRect(x: 200, y: 160, width: 900, height: 600), display: true)
        window.orderFrontRegardless()
        open(0, size: NSSize(width: 240, height: 160), color: .systemRed)
        await pause(0.4)

        var failures: [String] = []
        let first = await previewSize(0)
        guard matches(first, NSSize(width: 240, height: 160)) else {
            return unplacedTabs.isEmpty
                ? ["hovering a tab did not preview its window: \(String(describing: first))"]
                : ["the preview fixture could not target its tab"]
        }
        fixtures[0].setContentSize(NSSize(width: 260, height: 150))
        await pause(0.4)
        let resized = await previewSize(0)
        if !matches(resized, NSSize(width: 260, height: 150)) {
            failures.append("a resized window kept its earlier preview: \(String(describing: resized))")
        }
        open(1, size: NSSize(width: 200, height: 180), color: .systemBlue)
        await pause(0.4)
        let opened = await previewSize(1)
        if !matches(opened, NSSize(width: 200, height: 180)) {
            failures.append("a window opened after an earlier preview had no preview: \(String(describing: opened))")
        }
        if !unplacedTabs.isEmpty {
            failures.append("the preview fixture could not target tabs \(unplacedTabs)")
        }
        controller.setGroupsTabsByApp(true)
        controller.setSwitchesTabsOnHover(true)
        controller.setTabHoverSwitchDelay(0)
        chrome.layoutSubtreeIfNeeded()
        guard let icon = chrome.tabs.arrangedSubviews.first(where: { !$0.isHidden }) as? WorkspaceTabGroup,
              let event = NSEvent.mouseEvent(
                  with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 0,
                  windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0
              )
        else { return failures + ["could not locate the grouped preview fixture's icon"] }
        let iconFrame = window.convertToScreen(icon.convert(icon.bounds, to: nil))
        pointerLocation = NSPoint(x: iconFrame.midX, y: iconFrame.midY)
        icon.mouseEntered(with: event)
        let selected = controller.session.selectedID
        let location = window.convertPoint(fromScreen: pointerLocation)
        func clickEvent(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        model.focusedWindows.removeAll()
        NSApp.postEvent(clickEvent(.leftMouseUp), atStart: true)
        NSApp.sendEvent(clickEvent(.leftMouseDown))
        let expectedFocus = selected.flatMap { controller.session.managedByID[$0] }
            .flatMap { try? model.index(of: $0.candidate.element) }
        let chooserShown = chrome.isAppTabChooserShown
        if expectedFocus == nil || model.focusedWindows != [expectedFocus].compactMap({ $0 }) || chooserShown {
            failures.append("a single click on the expanded app icon did not dismiss the chooser and focus its "
                + "representative: focused \(model.focusedWindows), chooser shown \(chooserShown)")
        }
        icon.mouseEntered(with: event)
        let choices = NSApp.windows.filter { $0 !== window && $0.isVisible }
            .flatMap { descendants(of: $0.contentView) }.compactMap { $0 as? NSButton }
        for (index, size) in [NSSize(width: 260, height: 150), NSSize(width: 200, height: 180)].enumerated() {
            let element = model.windows[index].element
            let id = controller.session.windows.first { CFEqual($0.candidate.element, element) }?.id
            guard let id, let button = choices.first(where: {
                $0.cell?.representedObject as? UUID == id && !$0.title.isEmpty && $0.title != "×"
            }), let popover = button.window else { return failures + ["no expanded tab for preview \(index)"] }
            popover.contentView?.layoutSubtreeIfNeeded()
            let frame = popover.convertToScreen(button.convert(button.bounds, to: nil))
            pointerLocation = NSPoint(x: frame.midX, y: frame.midY)
            for _ in 0 ..< 60 {
                await pause(0.05)
                if chrome.isTabPreviewVisible, matches(chrome.tabPreviewFrame?.size, size) { break }
            }
            if !chrome.isTabPreviewVisible || !matches(chrome.tabPreviewFrame?.size, size) {
                let placed = popover.convertToScreen(button.convert(button.bounds, to: nil))
                failures.append("expanded tab \(index) did not show its \(size) thumbnail: "
                    + "pointer \(pointerLocation), button \(placed), "
                    + "hovered \(String(describing: chrome.hoveredAppChoiceID)), expected \(id)")
            }
            if chrome.tabPreviewFrame?.intersects(popover.frame) == true {
                failures.append("the thumbnail obscured the expanded bar")
            }
            if controller.session.selectedID != selected { failures.append("previewing an expanded tab selected it") }
            if index == 0 {
                controller.setShowsTabHoverPreview(false)
                await pause(0.15)
                if chrome.isTabPreviewVisible { failures.append("expanded tabs ignored disabled hover previews") }
                controller.setShowsTabHoverPreview(true)
            }
            if index == 1 {
                pointerLocation = NSPoint(x: 4, y: 4)
                await pause(0.15)
                if chrome.isTabPreviewVisible { failures.append("the expanded preview remained after pointer exit") }
            }
        }
        controller.setGroupsTabsByApp(false)
        if chrome.isTabPreviewVisible { failures.append("the thumbnail outlived its expanded tab") }
        return failures
    }

    /// Holding Control+Shift spreads numbered thumbnails of the other tabs over the panes; a click or a key closes it.
    static func runTabOverviewChecks() -> [String] {
        let model = Model(windowCount: 4)
        let controller = WorkspaceController(name: "Tab overview \(UUID())", access: access(for: model))
        let window = controller.window
        defer {
            controller.setNumberedTabHintsVisible(false)
            controller.quitting = true
            window.orderOut(nil)
        }
        guard let chrome = window.contentView as? WorkspaceChromeView else { return ["overview fixture has no chrome"] }
        window.setFrame(NSRect(x: 200, y: 160, width: 1000, height: 640), display: true)
        for index in 0 ..< 4 {
            controller.session.add(
                WindowCandidate(element: model.windows[index].element, application: .current, title: "Window \(index)")
            )
        }
        window.orderFrontRegardless()
        chrome.layoutSubtreeIfNeeded()
        controller.session.select(controller.session.tabIDs[0])
        controller.session.assumeOnOtherSpace(controller.session.tabIDs[2])
        var failures: [String] = []
        let overview = controller.tabOverview
        let targets = controller.session.numberedTabTargets
        controller.setNumberedTabHintsVisible(true)
        controller.showTabOverview()
        let panes = chrome.gridAreas.map { window.convertToScreen($0.convert($0.bounds, to: nil)) }
            .reduce(NSRect.null) { $0.union($1) }
        let items = overview.itemViews
        if !overview.isVisible || overview.frame != panes {
            failures.append("overview did not cover the panes: \(overview.frame) vs \(panes)")
        }
        if items.map(\.number) != [1, 2, 3] || targets.count != 3 {
            failures.append("overview did not number the other tabs 1–3: \(items.map(\.number))")
        }
        let bounds = items.first?.superview?.bounds ?? .zero
        for item in items {
            if !bounds.contains(item.frame) || item.frame.width < 150 {
                failures.append("overview thumbnail was clipped or tiny: \(item.frame) in \(bounds)")
            }
            guard let badge = item.badgeFrame, badge.minX < 20, badge.minY < 20, item.isFlipped,
                  item.thumbnailFrame.contains(badge)
            else {
                failures.append("number was not at the thumbnail's top-left: \(String(describing: item.badgeFrame))")
                continue
            }
        }
        let marked = items.map { $0.otherSpaceBadgeFrame != nil }
        if marked != [false, true, false] {
            failures.append("only thumbnail 2 should mark its window on another desktop: \(marked)")
        }
        if items.count > 1, let mark = items[1].otherSpaceBadgeFrame {
            let thumbnail = items[1].thumbnailFrame
            if !thumbnail.contains(mark) || mark.maxX < thumbnail.maxX - 20 || mark.minY > 20
                || items[1].badgeFrame.map(mark.intersects) != false
            {
                failures.append("other-desktop mark was not at the thumbnail's top-right: \(mark) in \(thumbnail)")
            }
            if items[1].toolTip?.contains(L("別のデスクトップにあります")) != true {
                failures.append("thumbnail 2's tooltip did not say it is on another desktop: \(items[1].toolTip ?? "")")
            }
        }
        if let item = items.dropFirst(2).first, let panelWindow = item.window {
            let center = item.convert(NSPoint(x: item.bounds.midX, y: item.bounds.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(
                    with: type, location: center, modifierFlags: [.control, .shift], timestamp: 0,
                    windowNumber: panelWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ) { panelWindow.sendEvent(event) }
            }
            if controller.session.selectedID != targets[2] || overview.isVisible {
                failures.append("Control-Shift-clicking thumbnail 3 did not switch to it and close the overview")
            }
        } else {
            failures.append("overview had no third thumbnail in a window")
        }
        controller.showTabOverview()
        if overview.isVisible { failures.append("overview reopened before Control+Shift was released") }
        controller.setNumberedTabHintsVisible(false)
        controller.setNumberedTabHintsVisible(true)
        controller.showTabOverview()
        if !overview.isVisible { failures.append("overview did not reopen after Control+Shift was pressed again") }
        controller.dismissTabOverview()
        if overview.isVisible { failures.append("a key press did not close the overview") }
        controller.setNumberedTabHintsVisible(false)
        controller.setNumberedTabHintsVisible(true)
        controller.showTabOverview()
        controller.setNumberedTabHintsVisible(false)
        if overview.isVisible { failures.append("releasing Control+Shift did not close the overview") }
        controller.showsTabOverview = false
        controller.setNumberedTabHintsVisible(true)
        controller.showTabOverview()
        if overview.isVisible { failures.append("overview opened while its setting was off") }
        controller.setNumberedTabHintsVisible(false)
        controller.showsTabOverview = true
        controller.tabOverviewDelay = 0.05
        controller.setNumberedTabHintsVisible(true)
        let deadline = Date().addingTimeInterval(0.6)
        while !overview.isVisible, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        if !overview.isVisible { failures.append("overview did not open after the configured delay") }
        controller.setNumberedTabHintsVisible(false)
        return failures
    }

    /// While the overview is shown, Control+Shift with the arrow keys picks a thumbnail, which Return or releasing
    /// Control+Shift switches to; Escape closes the overview without switching. The keys never reach the app in front.
    static func runTabOverviewKeyChecks() -> [String] {
        let model = Model(windowCount: 5)
        let controller = WorkspaceController(name: "Tab overview keys \(UUID())", access: access(for: model))
        let window = controller.window
        defer {
            controller.setNumberedTabHintsVisible(false)
            controller.quitting = true
            window.orderOut(nil)
        }
        guard let chrome = window.contentView as? WorkspaceChromeView else {
            return ["overview key fixture has no chrome"]
        }
        func settle(_ seconds: TimeInterval, until condition: () -> Bool = { false }) {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition(), Date() < deadline {
                if let event = NSApp.nextEvent(
                    matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true
                ) {
                    NSApp.sendEvent(event)
                }
            }
        }
        window.setFrame(NSRect(x: 200, y: 160, width: 1000, height: 640), display: true)
        for index in 0 ..< 5 {
            controller.session.add(
                WindowCandidate(element: model.windows[index].element, application: .current, title: "Window \(index)")
            )
        }
        window.orderFrontRegardless()
        chrome.layoutSubtreeIfNeeded()
        let tabs = controller.session.tabIDs
        controller.session.select(tabs[2])
        let overview = controller.tabOverview
        var failures: [String] = []
        func open() {
            controller.setNumberedTabHintsVisible(false)
            controller.setNumberedTabHintsVisible(true)
            controller.showTabOverview()
        }
        func highlighted() -> [Int] { overview.itemViews.indices.filter { overview.itemViews[$0].isChosen } }
        open()
        let frames = overview.itemViews.map(\.frame)
        guard overview.isVisible, controller.session.numberedTabTargets == [tabs[0], tabs[1], tabs[3], tabs[4]],
              frames.count == 4, frames[0].minY == frames[1].minY, frames[2].minY == frames[3].minY,
              frames[0].maxY < frames[2].minY, frames[0].minX < frames[1].minX
        else { return ["overview of tabs 1, 2, 4 and 5 was not two rows of two: \(frames)"] }
        if overview.selectedIndex != nil || !highlighted().isEmpty {
            failures.append("overview opened with a thumbnail already picked")
        }
        let steps: [(TabOverviewKey, Int, String)] = [
            (.move(.right), 2, "the first → did not pick the tab after the current one"),
            (.move(.right), 3, "→ did not move to the next thumbnail"),
            (.move(.right), 0, "→ on the last thumbnail did not wrap to the first"),
            (.move(.left), 3, "← on the first thumbnail did not wrap to the last"),
            (.move(.up), 1, "↑ did not move to the thumbnail above"),
            (.move(.up), 1, "↑ on the top row moved"),
            (.move(.down), 3, "↓ did not move to the thumbnail below"),
            (.move(.left), 2, "← did not move to the previous thumbnail")
        ]
        for (key, expected, message) in steps {
            overview.handle(key)
            if overview.selectedIndex != expected || highlighted() != [expected] {
                failures.append("\(message): picked \(String(describing: overview.selectedIndex)), "
                    + "highlighted \(highlighted())")
            }
        }
        overview.handle(.choose)
        if controller.session.selectedID != tabs[3] || overview.isVisible {
            failures.append("Return did not switch to the picked tab and close the overview")
        }

        // The current tab is now tab 4, so the first ← picks tab 3 just before it.
        open()
        overview.handle(.move(.left))
        if overview.selectedIndex != 2 { failures.append("the first ← did not pick the tab before the current one") }
        overview.handle(.cancel)
        if overview.isVisible || controller.session.selectedID != tabs[3] {
            failures.append("Escape did not close the overview without switching tabs")
        }
        controller.showTabOverview()
        if overview.isVisible { failures.append("overview reopened after Escape before Control+Shift was released") }
        controller.setNumberedTabHintsVisible(false, choosingOverviewSelection: true)
        if controller.session.selectedID != tabs[3] {
            failures.append("releasing Control+Shift after Escape switched tabs")
        }

        open()
        overview.handle(.move(.left))
        controller.setNumberedTabHintsVisible(false, choosingOverviewSelection: true)
        if controller.session.selectedID != tabs[2] || overview.isVisible {
            failures.append("releasing Control+Shift did not switch to the picked tab")
        }
        open()
        controller.setNumberedTabHintsVisible(false, choosingOverviewSelection: true)
        if controller.session.selectedID != tabs[2] {
            failures.append("releasing Control+Shift with nothing picked switched tabs")
        }
        open()
        overview.handle(.move(.right))
        controller.setNumberedTabHintsVisible(false)
        if controller.session.selectedID != tabs[2] {
            failures.append("hiding the overview for another workspace switched to the picked tab")
        }

        let arrowFlags: CGEventFlags = [.maskSecondaryFn, .maskNumericPad]
        if TabOverviewKey(keyCode: 124, flags: arrowFlags.union([.maskControl, .maskShift])) != .move(.right)
            || TabOverviewKey(keyCode: 124, flags: arrowFlags.union([.maskControl, .maskShift, .maskCommand])) != nil
            || TabOverviewKey(keyCode: 124, flags: arrowFlags.union(.maskShift)) != nil
            || TabOverviewKey(keyCode: 0, flags: [.maskControl, .maskShift]) != nil
        {
            failures.append("overview keys were not exactly Control+Shift with an arrow, Return or Escape")
        }

        guard WindowAccess.isTrusted else {
            print("tab overview keys: skipped posted keys without Accessibility permission")
            return failures
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        settle(2) { NSApp.isActive && window.isKeyWindow }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        else {
            // Posted keys would reach whichever app is in front.
            failures.append("overview key fixture could not come to the front to receive posted keys")
            return failures
        }
        final class Received {
            var keys: [UInt16] = []
            var described: [String] = []
        }
        let received = Received()
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            received.keys.append(event.keyCode)
            received.described.append("\(event.keyCode) \(modifiers)")
            return nil
        }
        defer { monitor.map(NSEvent.removeMonitor) }
        // Waits a little longer than the overview needs, so that a key the overview let through reaches the app.
        func press(_ keyCode: CGKeyCode, _ flags: CGEventFlags, until condition: () -> Bool) {
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: down)
                event?.flags = flags
                event?.post(tap: .cghidEventTap)
            }
            settle(1, until: condition)
            settle(0.3)
        }
        open()
        if !overview.capturesKeys { failures.append("overview did not take its keys from the app in front") }
        press(124, arrowFlags.union([.maskControl, .maskShift])) { overview.selectedIndex != nil }
        if overview.selectedIndex != 2 || !received.keys.isEmpty {
            failures.append("a pressed Control+Shift+→ did not pick a thumbnail, or also reached the app in front "
                + "(picked \(String(describing: overview.selectedIndex)), app got \(received.described))")
        }
        press(124, arrowFlags) { !received.keys.isEmpty }
        if received.keys != [124] || overview.selectedIndex != 2 {
            failures.append("a plain → did not reach the app in front while the overview was shown "
                + "(app got \(received.described), picked \(String(describing: overview.selectedIndex)))")
        }
        press(36, [.maskControl, .maskShift]) { !overview.isVisible }
        if overview.isVisible || controller.session.selectedID != tabs[3] || received.keys != [124] {
            failures.append("a pressed Control+Shift+Return did not switch to the picked tab, or reached the app "
                + "(app got \(received.described))")
        }
        if overview.capturesKeys { failures.append("overview kept taking keys after it closed") }
        return failures
    }

    /// Dragging the right button left or right over a workspace switches the tabs of the pane it started on, and
    /// other gestures perform the actions the settings give them. The gesture's events never reach the window under
    /// the pointer, a right click still arrives as a click, and presses elsewhere, with a modifier key, or with
    /// gestures turned off pass through.
    static func runMouseGestureChecks() -> [String] {
        final class WindowNumbers {
            var byModelIndex: [Int: CGWindowID] = [:]
        }
        let model = Model(windowCount: 4)
        let numbers = WindowNumbers()
        var client = access(for: model)
        client.windowID = { element in
            (try? model.index(of: element)).map { numbers.byModelIndex[$0] ?? CGWindowID(900_000 + $0) }
        }
        let controller = WorkspaceController(name: "Mouse gestures \(UUID())", access: client)
        let window = controller.window
        let monitor = MouseGestureMonitor { [controller] }
        var applicationActions: [MouseGestureAction] = []
        monitor.performApplicationAction = { action, target in
            if target === controller { applicationActions.append(action) }
        }
        var fixtures: [NSWindow] = []
        defer {
            monitor.stop()
            fixtures.forEach { $0.orderOut(nil) }
            controller.quitting = true
            window.orderOut(nil)
        }
        guard let chrome = window.contentView as? WorkspaceChromeView else { return ["gesture fixture has no chrome"] }
        window.setFrame(NSRect(x: 200, y: 160, width: 1000, height: 640), display: true)
        let session = controller.session
        session.setGrid(WorkspaceGridSize(columns: 2, rows: 1))
        for index in 0 ..< 4 {
            session.add(
                WindowCandidate(element: model.windows[index].element, application: .current, title: "Window \(index)")
            )
        }
        // Other applications' windows can come forward while this runs; presses must not reach them.
        window.level = .floating
        window.orderFrontRegardless()
        chrome.layoutSubtreeIfNeeded()
        let panes = chrome.gridAreas.map { window.convertToScreen($0.convert($0.bounds, to: nil)) }
        guard panes.count == 2, session.cells.count == 2, let left = session.cells[0], let right = session.cells[1]
        else { return ["gesture fixture did not show two panes: \(session.cells)"] }
        // Opaque windows of this process stand in for the managed windows shown in the panes.
        func fixtureWindow(_ frame: NSRect, color: NSColor) -> NSWindow {
            let fixture = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            fixture.isReleasedWhenClosed = false
            fixture.backgroundColor = color
            fixture.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
            fixture.orderFrontRegardless()
            fixtures.append(fixture)
            return fixture
        }
        let leftWindow = fixtureWindow(panes[0].insetBy(dx: 12, dy: 12), color: .systemTeal)
        let rightWindow = fixtureWindow(panes[1].insetBy(dx: 12, dy: 12), color: .systemOrange)
        let outside = fixtureWindow(NSRect(x: 20, y: 160, width: 160, height: 200), color: .systemPurple)
        func show(_ id: UUID?, in fixture: NSWindow) {
            let number = CGWindowID(fixture.windowNumber)
            numbers.byModelIndex = numbers.byModelIndex.filter { $0.value != number }
            if let element = id.flatMap({ session.managedByID[$0]?.candidate.element }),
               let index = try? model.index(of: element)
            {
                numbers.byModelIndex[index] = number
            }
        }
        show(left, in: leftWindow)
        show(right, in: rightWindow)
        monitor.isEnabled = true
        guard monitor.isRunning else { return ["the mouse gesture event tap did not start"] }

        let top = NSScreen.screens[0].frame.maxY
        var delivered: [String] = []
        var feedback: [String?] = []
        let pressNames: [NSEvent.EventType: String] = [
            .rightMouseDown: "down", .rightMouseDragged: "drag", .rightMouseUp: "up",
        ]
        func pump(_ seconds: TimeInterval, until done: () -> Bool = { false }) {
            let deadline = Date().addingTimeInterval(seconds)
            while !done(), Date() < deadline {
                guard let event = NSApp.nextEvent(
                    matching: .any, until: Date().addingTimeInterval(0.01), inMode: .default, dequeue: true
                )
                else { continue }
                // Only record right presses: one reaching the workspace would open its context menu modally.
                if let name = pressNames[event.type] {
                    delivered.append(name)
                } else {
                    NSApp.sendEvent(event)
                }
            }
        }
        /// Presses the right button at `start`, drags it by `offsets`, notes the feedback while it is still held,
        /// and releases it. The main thread keeps pumping events, so the pointer is driven from another thread.
        var failures: [String] = []
        func gesture(from start: NSPoint, by offsets: [CGVector], flags: CGEventFlags = []) {
            delivered = []
            feedback = []
            // Never right-drag over another application's window, where a context menu could pick an item.
            let front = NSWindow.windowNumber(at: start, belowWindowWithWindowNumber: 0)
            guard NSApp.windows.contains(where: { $0.windowNumber == front && $0.isVisible }) else {
                failures.append("skipped a press at \(start) that would reach another application's window \(front)")
                return
            }
            let held = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            let done = DispatchSemaphore(value: 0)
            let points = offsets.map { NSPoint(x: start.x + $0.dx, y: start.y + $0.dy) }
            DispatchQueue.global().async {
                let source = CGEventSource(stateID: .hidSystemState)
                func post(_ type: CGEventType, _ point: NSPoint, wait: useconds_t) {
                    let event = CGEvent(
                        mouseEventSource: source, mouseType: type,
                        mouseCursorPosition: CGPoint(x: point.x, y: top - point.y), mouseButton: .right
                    )
                    event?.flags = flags
                    event?.post(tap: .cghidEventTap)
                    usleep(wait)
                }
                post(.mouseMoved, start, wait: 100_000)
                post(.rightMouseDown, start, wait: 80000)
                for point in points { post(.rightMouseDragged, point, wait: 20000) }
                held.signal()
                release.wait()
                post(.rightMouseUp, points.last ?? start, wait: 150_000)
                done.signal()
            }
            pump(5) { held.wait(timeout: .now()) == .success }
            pump(0.15)
            feedback.append(monitor.feedbackText)
            release.signal()
            pump(5) { done.wait(timeout: .now()) == .success }
            pump(0.2)
            feedback.append(monitor.feedbackText)
        }
        func center(_ fixture: NSWindow) -> NSPoint { NSPoint(x: fixture.frame.midX, y: fixture.frame.midY) }
        let rightward = (1 ... 8).map { CGVector(dx: CGFloat($0) * 15, dy: 0) }
        let leftward = (1 ... 8).map { CGVector(dx: CGFloat($0) * -15, dy: 0) }
        let upward = (1 ... 8).map { CGVector(dx: 0, dy: CGFloat($0) * 12) }
        let downward = (1 ... 8).map { CGVector(dx: 0, dy: CGFloat($0) * -12) }
        func then(_ first: [CGVector], _ second: [CGVector]) -> [CGVector] {
            let end = first.last ?? CGVector(dx: 0, dy: 0)
            return first + second.map { CGVector(dx: end.dx + $0.dx, dy: end.dy + $0.dy) }
        }
        func hud(_ strokes: [MouseGestureDirection], _ action: MouseGestureAction) -> String {
            MouseGestureMonitor.feedback(for: MouseGesture(strokes)!, action)
        }
        let passedThrough: ([String]) -> Bool = { $0.first == "down" && $0.last == "up" && $0.contains("drag") }
        // The WindowServer passes presses through windows until they have drawn.
        pump(0.3)

        gesture(from: center(rightWindow), by: rightward)
        let next = session.cells[1]
        if next == nil || next == right || session.cells[0] != left {
            failures.append("dragging right over the right pane did not switch only its tab: \(session.cells)")
        }
        if !delivered.isEmpty { failures.append("a rightward gesture's events reached the window: \(delivered)") }
        if feedback != [hud([.right], .nextTab), nil] {
            failures.append("rightward gesture feedback while held and after release was \(feedback)")
        }
        show(next, in: rightWindow)

        gesture(from: center(rightWindow), by: leftward)
        if session.cells != [left, right] {
            failures.append("dragging left over the right pane did not switch back: \(session.cells)")
        }
        if !delivered.isEmpty { failures.append("a leftward gesture's events reached the window: \(delivered)") }
        if feedback != [hud([.left], .previousTab), nil] {
            failures.append("leftward gesture feedback while held and after release was \(feedback)")
        }
        show(right, in: rightWindow)

        gesture(from: center(leftWindow), by: [CGVector(dx: 4, dy: -3)])
        if session.cells != [left, right] { failures.append("a right click switched tabs: \(session.cells)") }
        if delivered != ["down", "up"] || feedback != [nil, nil] {
            failures.append("a right click was not replayed as a click without feedback: \(delivered), \(feedback)")
        }

        // ↓← has no action by default.
        gesture(from: center(leftWindow), by: then(downward, leftward))
        if session.cells != [left, right] || !delivered.isEmpty || feedback != [nil, nil] {
            failures.append(
                "an unassigned gesture acted, showed feedback or reached the window: \(session.cells), \(delivered), "
                    + "\(feedback)"
            )
        }

        gesture(from: center(leftWindow), by: then(upward, rightward))
        if applicationActions != [.nextWorkspace] || session.cells != [left, right] || !delivered.isEmpty
            || feedback != [hud([.up, .right], .nextWorkspace), nil]
        {
            failures.append(
                "↑→ did not ask for the next workspace: \(applicationActions), \(session.cells), \(delivered), "
                    + "\(feedback)"
            )
        }

        // Moving Next Tab to ↓→ frees →.
        var configuration = MouseGestureConfiguration.defaults
        configuration.isEnabled = true
        configuration.set(MouseGesture([.down, .right])!, for: .nextTab)
        monitor.configuration = configuration
        gesture(from: center(leftWindow), by: then(downward, rightward))
        let leftNext = session.cells[0]
        if leftNext == nil || leftNext == left || session.cells[1] != right || !delivered.isEmpty
            || feedback != [hud([.down, .right], .nextTab), nil]
        {
            failures.append(
                "↓→ bound to Next Tab did not switch the left pane: \(session.cells), \(delivered), \(feedback)"
            )
        }
        show(leftNext, in: leftWindow)
        gesture(from: center(leftWindow), by: rightward)
        if session.cells != [leftNext, right] || !delivered.isEmpty || feedback != [nil, nil] {
            failures.append("→ still acted after Next Tab moved to ↓→: \(session.cells), \(delivered), \(feedback)")
        }
        gesture(from: center(leftWindow), by: leftward)
        if session.cells != [left, right] {
            failures.append("← did not switch the left pane back: \(session.cells)")
        }
        show(left, in: leftWindow)
        configuration = MouseGestureConfiguration.defaults
        configuration.isEnabled = true
        monitor.configuration = configuration

        let tabButtons = chrome.tabs.arrangedSubviews.compactMap {
            ($0 as? WorkspaceTabGroup)?.arrangedSubviews.first as? NSButton
        }
        if let tab = tabButtons.first, let tabWindow = tab.window {
            let frame = tabWindow.convertToScreen(tab.convert(tab.bounds, to: nil))
            let point = NSPoint(x: frame.midX, y: frame.midY)
            let located = monitor.target(at: CGPoint(x: point.x, y: top - point.y))
            // The tab bar belongs to no pane, so the gesture switches the active one: the left pane acted last.
            let active = session.activeCell
            gesture(from: point, by: rightward)
            if active != 0 || session.cells[0] == left || session.cells[1] != right || !delivered.isEmpty {
                failures.append(
                    "dragging right over the tab bar did not switch the active pane \(active)'s tab: \(session.cells) "
                        + "from \([left, right]), \(delivered); tab \(frame) in window \(tabWindow.windowNumber) of "
                        + "workspace \(window.windowNumber), target \(String(describing: located))"
                )
            }
            show(session.cells[0], in: leftWindow)
        } else {
            failures.append("gesture fixture has no tab button")
        }

        let shown = session.cells
        gesture(from: center(outside), by: rightward)
        if session.cells != shown || !passedThrough(delivered) {
            failures.append("a press outside workspaces was held back or acted: \(delivered), \(session.cells)")
        }
        gesture(from: center(rightWindow), by: rightward, flags: .maskAlternate)
        if session.cells != shown || !passedThrough(delivered) {
            failures.append("an Option-right-drag was held back or acted: \(delivered), \(session.cells)")
        }
        monitor.isEnabled = false
        if monitor.isRunning { failures.append("turning mouse gestures off left the event tap running") }
        gesture(from: center(rightWindow), by: rightward)
        if session.cells != shown || !passedThrough(delivered) {
            failures.append("a right-drag with gestures off was held back or acted: \(delivered), \(session.cells)")
        }

        configuration.set(MouseGesture([.right, .up])!, for: .togglePanePin)
        monitor.configuration = configuration
        session.setPanePinned(true, at: 0)
        for pinned in [true, false] {
            session.activateCell(0)
            gesture(from: center(rightWindow), by: then(rightward, upward))
            if session.isPanePinned(1) != pinned || !session.isPanePinned(0) || session.activeCell != 1
                || session.cells != shown || !delivered.isEmpty
                || feedback != [hud([.right, .up], .togglePanePin), nil]
            {
                failures.append("the pin toggle gesture did not set only its starting pane's pin to \(pinned)")
            }
        }
        session.setPanePinned(false, at: 0)
        session.activateCell(0)
        for pinned in [true, false] {
            controller.performMouseGesture(.togglePanePin, cell: nil)
            if session.isPanePinned(0) != pinned || session.isPanePinned(1) || session.cells != shown {
                failures.append("the pin toggle over the tab bar did not set the active pane's pin to \(pinned)")
            }
        }

        configuration.set(MouseGesture([.left, .down])!, for: .toggleTabPin)
        monitor.configuration = configuration
        session.setPanePinned(true, at: 0)
        for pinned in [true, false] {
            session.activateCell(0)
            gesture(from: center(rightWindow), by: then(leftward, downward))
            if session.isTabPinned(right) != pinned || session.isTabPinned(left) || !session.isPanePinned(0)
                || session.activeCell != 1 || session.cells != shown || !delivered.isEmpty
                || feedback != [hud([.left, .down], .toggleTabPin), nil]
            {
                failures.append("the tab pin gesture did not set only its starting tab's pin to \(pinned)")
            }
        }
        session.setPanePinned(false, at: 0)
        session.activateCell(0)
        guard let activeTab = session.cells[0] else { return failures + ["the active pane had no tab to pin"] }
        for pinned in [true, false] {
            controller.performMouseGesture(.toggleTabPin, cell: nil)
            if session.isTabPinned(activeTab) != pinned || session.isTabPinned(right) || session.cells != shown {
                failures.append(
                    "the tab pin toggle over the tab bar did not affect the active pane's tab: "
                        + "expected \(pinned), active \(session.activeCell), cells \(session.cells), "
                        + "active tab \(session.isTabPinned(activeTab)), right \(session.isTabPinned(right))"
                )
            }
        }

        configuration.set(MouseGesture([.down, .right])!, for: .splitPaneHorizontally)
        configuration.set(MouseGesture([.down, .left])!, for: .splitPaneVertically)
        configuration.set(MouseGesture([.left, .up])!, for: .unsplitPanes)
        monitor.configuration = configuration
        let tabsBeforeSplitting = session.windows.map(\.id)
        let beforeSplitting = chrome.stage.paneLayout
        let untouchedLeft = session.cells[0]
        let splitWindow = session.cells[1]
        session.activateCell(0)
        session.setPanePinned(true, at: 1)
        show(splitWindow, in: rightWindow)
        gesture(from: center(rightWindow), by: then(downward, leftward))
        guard session.cells.count == 3, chrome.gridAreas.count == 3 else {
            return failures + ["the assigned top/bottom gesture did not split its pinned pane: \(session.cells)"]
        }
        if session.customLayout != beforeSplitting.splittingPane(at: 1, axis: .vertical)
            || session.cells[0] != untouchedLeft || session.cells[1] != splitWindow || session.activeCell != 1
            || !session.isPanePinned(1) || !delivered.isEmpty
            || feedback != [hud([.down, .left], .splitPaneVertically), nil]
        {
            failures.append("the top/bottom gesture changed the wrong pane, its pin or its feedback")
        }

        func positionRightWindow() {
            chrome.layoutSubtreeIfNeeded()
            let area = chrome.gridAreas[1]
            rightWindow.setFrame(window.convertToScreen(area.convert(area.bounds, to: nil)).insetBy(dx: 12, dy: 12),
                                 display: true)
            show(session.cells[1], in: rightWindow)
            pump(0.3)
        }
        positionRightWindow()
        let beforeHorizontalSplit = chrome.stage.paneLayout
        session.activateCell(0)
        gesture(from: center(rightWindow), by: then(downward, rightward))
        guard session.cells.count == 4, chrome.gridAreas.count == 4 else {
            return failures + ["the assigned left/right gesture did not split its pinned pane: \(session.cells)"]
        }
        if session.customLayout != beforeHorizontalSplit.splittingPane(at: 1, axis: .horizontal)
            || session.cells[0] != untouchedLeft || session.cells[1] != splitWindow || session.activeCell != 1
            || !delivered.isEmpty || feedback != [hud([.down, .right], .splitPaneHorizontally), nil]
        {
            failures.append("the left/right gesture did not split only its starting pane with the assigned feedback")
        }

        positionRightWindow()
        session.activateCell(3)
        gesture(from: center(rightWindow), by: then(leftward, upward))
        if session.cells != [splitWindow] || session.customLayout != nil || session.gridSize != .single
            || !session.pinnedCells.isEmpty || session.windows.map(\.id) != tabsBeforeSplitting
            || !delivered.isEmpty || feedback != [hud([.left, .up], .unsplitPanes), nil]
        {
            failures.append("the unsplit gesture did not keep its pane's window and all tabs in a single pane")
        }
        monitor.isEnabled = false
        controller.performMouseGesture(.unsplitPanes, cell: nil)
        if session.cells != [splitWindow] || session.windows.map(\.id) != tabsBeforeSplitting {
            failures.append("removing splits again from the tab bar changed an already-single pane")
        }
        for cell in [0, nil] {
            controller.performMouseGesture(.togglePanePin, cell: cell)
            if !session.pinnedCells.isEmpty || session.cells != [splitWindow] {
                failures.append("the pin toggle pinned or changed an unsplit pane")
            }
        }
        controller.performMouseGesture(.splitPaneHorizontally, cell: nil)
        if session.cells.count != 2 || chrome.stage.displayedGridSize != WorkspaceGridSize(columns: 2, rows: 1) {
            failures.append("the left/right gesture over the tab bar did not split the active pane")
        }

        // Other actions reach the workspace the same way as the tab gestures above.
        controller.performMouseGesture(.nextPane, cell: 0)
        if session.activeCell != 1 { failures.append("Next Pane from the left pane did not activate the right one") }
        controller.performMouseGesture(.previousPane, cell: nil)
        if session.activeCell != 0 { failures.append("Previous Pane did not return to the left pane") }
        let count = session.windows.count
        let released = session.cells[1]
        controller.performMouseGesture(.releaseTab, cell: 1)
        if session.windows.count != count - 1 || session.windows.contains(where: { $0.id == released }) {
            failures.append("Release Tab over the right pane did not release its window: \(session.cells)")
        }
        return failures
    }

    static func runTabHoverSwitchPolicyChecks() -> [String] {
        var failures: [String] = []
        let suite = "WindowDock.TabHoverSwitchDelaySmoke.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            return ["tab hover switch delay fixture could not create isolated defaults"]
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        let delaySettings = TabHoverSwitchDelaySettings(defaults: defaults)
        if delaySettings.seconds != TabHoverSwitchDelaySettings.defaultDelay {
            failures.append("tab hover switch delay did not use the 600 ms default")
        }
        defaults.set(1.25, forKey: "tabHoverSwitchDelay")
        if delaySettings.seconds != 1.25 {
            failures.append("tab hover switch delay did not load the saved delay")
        }
        defaults.set(3.01, forKey: "tabHoverSwitchDelay")
        if delaySettings.seconds != TabHoverSwitchDelaySettings.defaultDelay {
            failures.append("tab hover switch delay did not reject a delay above the supported range")
        }

        var policy = TabHoverSwitchPolicy()
        let first = UUID()
        let second = UUID()
        policy.mouseEntered(first)
        if policy.shouldSwitch(id: first, enabled: false, selectedID: second, availableTabIDs: [first, second])
            || policy.shouldSwitch(id: first, enabled: true, selectedID: first, availableTabIDs: [first, second])
            || !policy.shouldSwitch(id: first, enabled: true, selectedID: second, availableTabIDs: [first, second])
        {
            failures.append("hover switch policy did not respect the setting and selected tab")
        }
        if policy.mouseExited(second) || !policy.shouldSwitch(
            id: first, enabled: true, selectedID: second, availableTabIDs: [first, second]
        )
        {
            failures.append("leaving a different tab cancelled the current hover")
        }
        if !policy.mouseExited(first) || policy.shouldSwitch(
            id: first, enabled: true, selectedID: second, availableTabIDs: [first, second]
        )
        {
            failures.append("leaving the hovered tab did not cancel its pending switch")
        }
        policy.mouseEntered(first)
        if policy.shouldSwitch(id: first, enabled: true, selectedID: second, availableTabIDs: [second]) {
            failures.append("hover switch selected a tab that is no longer available")
        }
        return failures
    }

    static func runChecks() -> [String] {
        var failures: [String] = []
        failures += runSameAppTabOrderChecks()
        failures += runPreviousUsedTabChecks()
        failures += runTabSearchChecks()
        failures += runTabWheelChecks()
        failures += runTabPreviewPanelChecks()
        failures += runTabOverviewChecks()
        failures += runTabOverviewKeyChecks()
        failures += runTabHoverSwitchPolicyChecks()
        failures += runNewTabChecks()
        failures += runNestedPaneChecks()
        failures += runPanePinChecks()
        failures += runPaneGroupChecks()
        failures += runPaneGroupUIChecks()
        failures += runCombinedTabAppChooserChecks()
        failures += runTabSelectionFeedbackChecks()
        failures += runNestedPaneUIChecks()
        failures += runNestedPaneLimitChecks()
        failures += runPaneRatioChecks()
        failures += runReleaseNotesChecks()
        failures += runNestedPaneMinimumChecks()
        failures += runManyTabMoveChecks()
        failures += runRemovalApertureChecks()
        failures += runCloseOnReleaseChecks()
        failures += runDisplacedWindowChecks()
        failures += runEmptyWorkspaceDeletionChecks()
        failures += runAutoGroupChecks()
        failures += runWindowEventRefitChecks()
        failures += runWindowEventReturnPolicyChecks()
        failures += runReresolveChecks()
        failures += runUnresponsiveApplicationChecks()
        failures += runUnresponsiveAutoGroupChecks()
        failures += runTabTransferRevealChecks()
        failures += runOutsideTabDropChecks()
        failures += runTabSendMenuChecks()
        failures += runConstraintNoticeChecks()
        failures += runTransferChecks()
        failures += runWorkspaceMergeChecks()
        failures += runRegisteredWindowDragChecks()
        failures += runExternalWindowDropChecks()
        failures += runExternalFocusChecks()
        failures += runKeyboardFocusChecks()
        failures += runWindowInsertionChecks()
        let (orderingSession, orderingModel) = fixture()
        let originalOrder = orderingSession.windows.map(\.id)
        let originalCells = orderingSession.cells
        orderingSession.reorderWindows([originalOrder[2], originalOrder[1], originalOrder[0]])
        if orderingSession.windows.map(\.id) != [originalOrder[2], originalOrder[1], originalOrder[0]]
            || orderingSession.cells != originalCells || orderingModel.changeCount != 1
            || !orderingModel.operations.isEmpty
        {
            failures.append("reordering tabs changed pane assignments or window state")
        }
        orderingSession.reorderWindows([originalOrder[0], originalOrder[0], originalOrder[2]])
        if orderingSession.windows.map(\.id) != [originalOrder[2], originalOrder[1], originalOrder[0]]
            || orderingModel.changeCount != 1
        {
            failures.append("invalid tab order changed the session")
        }

        let (session, model) = fixture()
        guard session.windows.count == 3 else { return ["stacked fixture could not register windows"] }
        let ids = session.windows.map(\.id)

        for _ in 0 ..< 10 {
            for id in ids { session.select(id) }
        }

        let expectedRaises = (0 ..< 10).flatMap { _ in (0 ..< 3).map(Operation.raise) }
        if model.operations != expectedRaises {
            failures.append("stacked switching minimized/restored, moved or resized an already aligned window")
        }
        if model.windows.prefix(3).contains(where: { $0.minimized || $0.frame != model.target }) {
            failures.append("stacked tabs are not all visible at the same frame")
        }
        model.operations.removeAll()
        model.target.origin.x += 70
        session.sync()
        if model.operations != [.move(0), .move(1), .move(2), .raise(2)]
            || model.windows.prefix(3).contains(where: { $0.frame != model.target })
        {
            failures.append("moving the workspace did not move the entire stack without resizing")
        }
        model.operations.removeAll()
        model.target.size.width -= 100
        session.sync()
        if model.operations != [.resize(0), .resize(1), .resize(2), .raise(2)]
            || model.windows.prefix(3).contains(where: { $0.frame != model.target })
        {
            failures.append("resizing the workspace left background tabs behind or above the selected tab")
        }
        model.operations.removeAll()
        session.sync()
        if !model.operations.isEmpty { failures.append("unchanged workspace repeated frame writes") }

        model.windows[0].frame = model.windows[0].originalFrame
        session.select(ids[0])
        if model.windows[0].frame != model.target || model.operations != [.resize(0), .raise(0)] {
            failures.append("selecting a manually displaced tab did not realign it")
        }
        model.operations.removeAll()
        model.windows[1].minimized = true
        session.suspend()
        session.suspend()
        if model.windows.prefix(3).contains(where: { !$0.minimized })
            || model.operations != [.minimize(0, true), .minimize(2, true)]
        {
            failures.append("workspace suspension did not minimize all tabs exactly once")
        }
        model.target.origin.y += 40
        session.resume()
        if model.windows[0].minimized || model.windows[2].minimized || !model.windows[1].minimized
            || model.windows[0].frame != model.target || model.windows[2].frame != model.target
            || model.operations.last != .raise(0)
        {
            failures.append("resume did not restore the stack while preserving a manually minimized inactive tab")
        }
        if !session.remove(ids[0]) || session.selectedID != ids[1]
            || model.windows[0].frame != model.windows[0].originalFrame || model.windows[0].minimized
        {
            failures.append("removing the selected tab did not restore it and present the next tab")
        }
        if !session.restoreAll().isEmpty
            || model.windows.prefix(3).contains(where: {
                $0.frame != $0.originalFrame || $0.minimized != $0.originallyMinimized
            })
        {
            failures.append("stacked tabs did not restore their original frames and minimized states")
        }
        if model.windows[3].frame != model.windows[3].originalFrame
            || model.windows[3].minimized != model.windows[3].originallyMinimized
        {
            failures.append("unregistered sibling window was modified")
        }
        return failures + checkPartialFailures() + checkBatchAddition() + checkSplitSelection(layout: .sideBySide)
            + checkSplitSelection(layout: .stacked) + checkGrid() + checkGridConstraints() + checkInput()
    }

    private static func gridTargets(_ size: WorkspaceGridSize) -> [Int: CGRect] {
        let width = (1600 - CGFloat(size.columns - 1) * 32) / CGFloat(size.columns)
        let height = (1000 - CGFloat(size.rows - 1) * 32) / CGFloat(size.rows)
        return Dictionary(
            uniqueKeysWithValues: (0 ..< size.cellCount).map { index in
                (
                    index,
                    CGRect(
                        x: 200 + CGFloat(index % size.columns) * (width + 32),
                        y: 160 + CGFloat(index / size.columns) * (height + 32),
                        width: width, height: height
                    )
                )
            }
        )
    }

    private static func configureGridFixture(_ session: WindowSession, _ model: Model) {
        session.onChange = { [weak session] in
            model.changeCount += 1
            if let session { model.gridTargets = gridTargets(session.gridSize) }
        }
        model.gridTargets = gridTargets(session.gridSize)
    }

    private static func checkGrid() -> [String] {
        var failures: [String] = []
        let (session, model) = fixture(registering: Array(0 ..< 17), windowCount: 18)
        let ids = session.windows.map(\.id)
        configureGridFixture(session, model)
        session.setGrid(WorkspaceGridSize(columns: 4, rows: 4))
        if session.gridSize.cellCount != 16 || session.visibleWindows.count != 16
            || Set(session.cells.compactMap { $0 }).count != 16 || model.paneFrames.count != 16
        {
            failures.append("4x4 grid did not display sixteen distinct windows")
        }
        let visibleFrames = Array(model.paneFrames.values)
        for index in visibleFrames.indices {
            for other in visibleFrames.indices where other > index {
                if visibleFrames[index].intersects(visibleFrames[other]) {
                    failures.append("4x4 grid published overlapping actual window frames")
                }
            }
        }
        let oldCells = session.cells
        model.operations.removeAll()
        session.activateCell(15)
        if session.activeCell != 15 || !model.operations.isEmpty {
            failures.append("activating a grid cell changed external windows")
        }
        guard let hidden = ids.first(where: { !oldCells.contains($0) }) else {
            return failures + ["4x4 fixture has no hidden window"]
        }
        if let source = session.cells[0], let destination = session.cells[15] {
            session.moveWindow(source, toCell: 15)
            if session.cells[15] != source || session.cells[0] != destination
                || Array(session.cells[1 ..< 15]) != Array(oldCells[1 ..< 15]) || session.selectedID != source
                || model.paneFrames[source] != model.gridTargets?[15]
                || model.paneFrames[destination] != model.gridTargets?[0]
            {
                failures.append("pane exchange did not swap only the two displayed windows and their actual frames")
            }
        }
        let swapped = session.cells
        session.select(hidden)
        if session.cells[15] != hidden || Array(session.cells.prefix(15)) != Array(swapped.prefix(15)) {
            failures.append("selecting a hidden tab changed a cell other than the active one")
        }
        session.setGrid(WorkspaceGridSize(columns: 3, rows: 4))
        if session.gridSize.columns != 3 || session.gridSize.rows != 4 || session.selectedID != hidden
            || Set(session.cells.compactMap { $0 }).count != 12
        {
            failures.append("shrinking only the column count lost the active window or duplicated cells")
        }
        session.setGrid(.single)
        if session.selectedID != hidden || model.paneFrames.count != 1
            || model.windows.prefix(17).contains(where: { $0.frame != gridTargets(.single)[0] })
        {
            failures.append("collapsing a grid did not reunite hidden stacks behind the active tab")
        }
        session.setGrid(WorkspaceGridSize(columns: 5, rows: 1))
        if session.gridSize != .single || model.notices.last?.needsAttention != true {
            failures.append("invalid grid dimensions were accepted or rejected silently")
        }
        if !session.restoreAll().isEmpty
            || model.windows.contains(where: {
                $0.frame != $0.originalFrame || $0.minimized != $0.originallyMinimized
            })
        {
            failures.append("sixteen-cell lifecycle changed original states or an unregistered sibling")
        }

        let (emptySession, emptyModel) = fixture(registering: [], windowCount: 4)
        configureGridFixture(emptySession, emptyModel)
        emptySession.setGrid(WorkspaceGridSize(columns: 2, rows: 2))
        emptySession.activateCell(3)
        emptySession.add(
            Array(emptyModel.windows.prefix(3)).map {
                WindowCandidate(element: $0.element, application: .current, title: "Fill empty cells")
            }
        )
        if emptySession.visibleWindows.count != 3 || Set(emptySession.cells.compactMap { $0 }).count != 3
            || emptySession.cells[3] != emptySession.windows.first?.id
        {
            failures.append("batch addition did not fill distinct empty grid cells starting at the active cell")
        }
        guard let emptyCell = emptySession.cells.firstIndex(where: { $0 == nil }) else {
            return failures + ["batch fixture has no remaining empty cell"]
        }
        let movedID = emptySession.windows.last!.id
        let previous = emptySession.cellIndex(for: movedID)!
        emptySession.moveWindow(movedID, toCell: emptyCell)
        if emptySession.cells[emptyCell] != movedID || emptySession.cells[previous] != nil
            || emptySession.visibleWindows.count != 3
        {
            failures.append("moving a displayed tab into an empty cell duplicated it or lost another pane")
        }
        emptySession.activateCell(previous)
        emptySession.cycle(1)
        if emptySession.selectedID != emptySession.windows.first?.id || emptySession.activeCell != 3 {
            failures.append("keyboard cycling from an empty cell did not select the first registered tab")
        }
        return failures
    }

    private static func checkGridConstraints() -> [String] {
        var failures: [String] = []
        let (session, model) = fixture(registering: [0, 1, 2, 3])
        configureGridFixture(session, model)
        model.windows[3].minimumSize.width = 900
        var learned: [Int: CGSize] = [:]
        session.fitMinimumSizes = { [weak session] sizes in
            learned = sizes
            guard let session else { return false }
            guard session.gridSize.columns == 2, session.gridSize.rows == 2 else { return true }
            if (sizes[0]?.width ?? 0) > 784 {
                model.gridTargets = [
                    0: CGRect(x: 200, y: 160, width: 900, height: 484),
                    1: CGRect(x: 1132, y: 160, width: 668, height: 484),
                    2: CGRect(x: 200, y: 676, width: 900, height: 484),
                    3: CGRect(x: 1132, y: 676, width: 668, height: 484),
                ]
            }
            return true
        }
        session.setGrid(WorkspaceGridSize(columns: 2, rows: 2))
        if session.gridSize.cellCount != 4 || learned[0] != CGSize(width: 900, height: 0) || model.paneFrames.count != 4
            || model.windows[3].frame != model.gridTargets?[0]
        {
            failures.append("actual minimum width was not learned and fitted without inventing a minimum height")
        }
        let frames = Array(model.paneFrames.values)
        for index in frames.indices {
            if frames.indices.contains(where: { $0 != index && frames[index].intersects(frames[$0]) }) {
                failures.append("minimum-size correction left overlapping windows")
                break
            }
        }
        let (blocked, blockedModel) = fixture()
        configureGridFixture(blocked, blockedModel)
        blockedModel.windows[1].minimumSize.width = 1500
        blocked.fitMinimumSizes = { sizes in sizes.values.allSatisfy { $0.width <= 1000 } }
        blocked.setGrid(WorkspaceGridSize(columns: 2, rows: 2))
        if blocked.gridSize != .single || blockedModel.paneFrames.count != 1
            || blockedModel.notices.last?.needsAttention != true
            || blockedModel.notices.last?.text.contains("1×1") != true
        {
            failures.append("infeasible minimum sizes did not reject the overlapping grid explicitly")
        }
        return failures
    }

    private static func checkShortcutTabBarReveal() -> [String] {
        let controller = WorkspaceController(name: "Shortcut tab bar")
        defer { controller.finishClosing() }
        controller.window.orderFrontRegardless()
        controller.setAutoHideTabs(true)
        guard let chrome = controller.window.contentView as? WorkspaceChromeView,
              let panel = chrome.autoHiddenToolbarPanel, !panel.isVisible
        else { return ["shortcut fixture did not start with a hidden tab bar"] }
        let outside = NSPoint(x: controller.window.frame.maxX + 80, y: controller.window.frame.midY)
        let start = ProcessInfo.processInfo.systemUptime
        func modifiers(_ flags: NSEvent.ModifierFlags, frontPID: pid_t = 2) {
            controller.setNumberedTabHintsVisible(WorkspaceShortcutContext.usesNumberedTabShortcuts(
                for: flags, ownPID: 1, frontPID: frontPID, visiblePIDs: [2], enabled: true
            ))
        }
        modifiers(.control)
        if panel.isVisible { return ["Control alone revealed the auto-hidden tab bar"] }
        modifiers([.control, .shift], frontPID: 3)
        if panel.isVisible { return ["Control Shift in an unrelated app revealed the auto-hidden tab bar"] }
        modifiers([.control, .shift])
        guard panel.isVisible else { return ["pressing Control Shift did not reveal the auto-hidden tab bar"] }
        controller.updateAutoHiddenTabBar(at: outside, now: start + 5)
        guard panel.isVisible else { return ["the auto-hidden tab bar disappeared while Control Shift was held"] }
        modifiers(.shift)
        controller.updateAutoHiddenTabBar(at: NSPoint(x: panel.frame.midX, y: panel.frame.midY), now: start + 6)
        guard panel.isVisible else { return ["releasing Control hid the tab bar under the pointer"] }
        controller.updateAutoHiddenTabBar(at: outside, now: start + 7)
        return panel.isVisible ? ["the tab bar stayed visible after releasing Control"] : []
    }

    /// The auto-hidden top tab bar leaves the native close, minimize and zoom buttons over the panes, where clicks go
    /// to the pane window; the revealed bar must offer them instead.
    private static func checkAutoHiddenWindowButtons() -> [String] {
        let controller = WorkspaceController(name: "Auto-hidden window buttons")
        defer { controller.finishClosing() }
        let window = controller.window
        window.setFrame(NSRect(x: 160, y: 160, width: 900, height: 600), display: true)
        window.orderFrontRegardless()
        controller.setAutoHideTabs(true)
        guard let chrome = window.contentView as? WorkspaceChromeView,
              let panel = chrome.autoHiddenToolbarPanel
        else { return ["window-button fixture has no auto-hidden tab bar"] }
        var failures: [String] = []
        let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        if types.contains(where: { window.standardWindowButton($0)?.isHidden == false }) {
            failures.append("native window buttons stayed over the panes while the top tab bar was auto-hidden")
        }
        let corner = NSPoint(x: window.frame.minX + 20, y: window.frame.maxY - 3)
        let start = ProcessInfo.processInfo.systemUptime
        controller.updateAutoHiddenTabBar(at: corner, now: start)
        controller.updateAutoHiddenTabBar(at: corner, now: start + 0.1)
        guard panel.isVisible else { return failures + ["hovering the top-left corner did not reveal the tab bar"] }
        panel.contentView?.layoutSubtreeIfNeeded()
        func buttons(in view: NSView) -> [NSButton] {
            view.subviews.flatMap { subview -> [NSButton] in
                if let button = subview as? NSButton { return [button] }
                return buttons(in: subview)
            }
        }
        let all = panel.contentView.map(buttons) ?? []
        func button(_ action: Selector) -> NSButton? {
            all.first { $0.action == action && $0.target === window && !$0.isHiddenOrHasHiddenAncestor }
        }
        let close = button(#selector(NSWindow.performClose(_:)))
        let minimize = button(#selector(NSWindow.performMiniaturize(_:)))
        guard let zoom = button(#selector(NSWindow.performZoom(_:))), close != nil, minimize != nil
        else { return failures + ["the revealed tab bar did not offer close, minimize and zoom buttons"] }
        for case let shown? in [close, minimize, zoom] {
            let frame = panel.convertToScreen(shown.convert(shown.bounds, to: nil))
            if !panel.frame.contains(frame) || frame.width < 10 {
                failures.append("a window button in the revealed tab bar was clipped: \(frame) in \(panel.frame)")
            }
        }
        let zoomEnd = zoom.convert(zoom.bounds, to: nil).maxX
        if zoomEnd > chrome.workspaceButton.convert(chrome.workspaceButton.bounds, to: nil).minX {
            failures.append("the revealed tab bar's zoom button overlapped the workspace name")
        }
        // Revealing the bar is a deliberate gesture; gray buttons look disabled until a click activates WindowDock.
        if let content = panel.contentView, let close,
           let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds)
        {
            content.cacheDisplay(in: content.bounds, to: bitmap)
            // Off the glyph the button draws while the pointer is over it.
            let center = content.convert(
                NSPoint(x: close.bounds.midX, y: close.bounds.midY + close.bounds.height * 0.3),
                from: close
            )
            let scale = CGFloat(bitmap.pixelsWide) / content.bounds.width
            let y = content.isFlipped ? center.y : content.bounds.height - center.y
            let pixel = bitmap.colorAt(x: Int(center.x * scale), y: Int(y * scale))?.usingColorSpace(.deviceRGB)
            if (pixel?.redComponent ?? 0) - (pixel?.greenComponent ?? 1) < 0.3 {
                failures.append("the revealed tab bar's close button was gray while WindowDock was inactive: "
                    + "\(String(describing: pixel)), active=\(NSApp.isActive)")
            }
        }
        let before = window.frame
        // A real click goes through the panel, which first asks to activate WindowDock.
        let zoomCenter = zoom.convert(NSPoint(x: zoom.bounds.midX, y: zoom.bounds.midY), to: nil)
        if let up = NSEvent.mouseEvent(
               with: .leftMouseUp, location: zoomCenter, modifierFlags: [],
               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
               eventNumber: 41, clickCount: 1, pressure: 0
           ),
           let down = NSEvent.mouseEvent(
               with: .leftMouseDown, location: zoomCenter, modifierFlags: [],
               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
               eventNumber: 40, clickCount: 1, pressure: 1
           )
        {
            // Deliver both like real clicks: through the application's event loop, not a nested tracking loop.
            NSApp.postEvent(down, atStart: false)
            NSApp.postEvent(up, atStart: false)
            let deadline = Date().addingTimeInterval(0.5)
            while Date() < deadline {
                if let event = NSApp.nextEvent(matching: .any, until: deadline, inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
            }
        }
        if window.frame == before { failures.append("the tab bar's zoom button did not zoom the workspace") }
        window.setFrame(before, display: true)
        controller.setAutoHideTabs(false)
        if types.contains(where: { window.standardWindowButton($0)?.isHidden != false }) {
            failures.append("native window buttons did not return when the tab bar stopped hiding")
        }
        return failures
    }

    private static func checkInput() -> [String] {
        var failures = checkShortcutTabBarReveal()
        failures += checkAutoHiddenWindowButtons()
        failures += checkKeyboardShortcutSettingsWindow()
        failures += checkMouseGestureSettingsWindow()
        func key(
            _ flags: NSEvent.ModifierFlags = .control, code: UInt16 = 48, characters: String = "\t"
        ) -> NSEvent {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            )!
        }
        var context = WorkspaceShortcutContext()
        let shortcuts = KeyboardShortcutConfiguration.defaults
        let (numbered, _) = fixture(registering: [0, 1, 2])
        let numberedTargets = numbered.numberedTabTargets
        if let currentTab = numbered.selectedID,
           numberedTargets.count == numbered.tabEntries.count - 1,
           !numberedTargets.contains(currentTab) {
            numbered.select(numberedTargets[0])
            let selectedTargets = numbered.numberedTabTargets
            let selectedTargetsValid = numbered.selectedID.map {
                !selectedTargets.contains($0) && selectedTargets.count == numbered.tabEntries.count - 1
            } ?? false
            if !selectedTargetsValid {
                failures.append("numbered shortcut targets did not update after switching tabs")
            }
        } else {
            failures.append("numbered shortcuts did not exclude the currently selected tab")
        }
        let (singleTab, _) = fixture(registering: [0])
        if !singleTab.numberedTabTargets.isEmpty {
            failures.append("a workspace with only the current tab exposed a numbered shortcut target")
        }
        var disabledShortcuts = shortcuts
        disabledShortcuts.setEnabled(false, for: .nextTab)
        if context.direction(
            for: key(),
            ownPID: 1,
            frontPID: 2,
            visiblePIDs: [2],
            next: disabledShortcuts.binding(for: .nextTab),
            previous: disabledShortcuts.binding(for: .previousTab)
        ) != nil
        {
            failures.append("disabled Control Tab switching still intercepted the shortcut")
        }
        if context.direction(
            for: key(), ownPID: 1, frontPID: 2, visiblePIDs: [2],
            next: shortcuts.binding(for: .nextTab), previous: shortcuts.binding(for: .previousTab)
        ) != 1 {
            failures.append("Control Tab was not accepted from a visible external window")
        }
        for _ in 0 ..< 30 {
            if context.direction(
                for: key(), ownPID: 1, frontPID: 2, visiblePIDs: [3],
                next: shortcuts.binding(for: .nextTab), previous: shortcuts.binding(for: .previousTab)
            ) != 1 {
                failures.append("continuous Control Tab stopped after AXRaise left keyboard focus in the previous app")
                break
            }
        }
        if context.direction(
            for: key([.control, .shift, .capsLock]), ownPID: 1, frontPID: 2, visiblePIDs: [3],
            next: shortcuts.binding(for: .nextTab), previous: shortcuts.binding(for: .previousTab)
        ) != -1 {
            failures.append("reverse switching or Caps Lock support regressed")
        }
        context.reset()
        if context.direction(
            for: key(), ownPID: 1, frontPID: 2, visiblePIDs: [3],
            next: shortcuts.binding(for: .nextTab), previous: shortcuts.binding(for: .previousTab)
        ) != nil {
            failures.append("a mouse click did not end the retained shortcut focus context")
        }
        _ = context.direction(
            for: key(), ownPID: 1, frontPID: 2, visiblePIDs: [2],
            next: shortcuts.binding(for: .nextTab), previous: shortcuts.binding(for: .previousTab)
        )
        context.applicationDidActivate(9)
        if context.direction(
            for: key(), ownPID: 1, frontPID: 2, visiblePIDs: [3],
            next: shortcuts.binding(for: .nextTab), previous: shortcuts.binding(for: .previousTab)
        ) != nil
            || context.direction(
                for: key([.control, .command]), ownPID: 1, frontPID: 1, visiblePIDs: [],
                next: shortcuts.binding(for: .nextTab), previous: shortcuts.binding(for: .previousTab)
            ) != nil
        {
            failures.append("shortcut context survived an unrelated app activation or accepted a different shortcut")
        }
        _ = context.direction(
            for: key(), ownPID: 1, frontPID: 2, visiblePIDs: [2],
            next: shortcuts.binding(for: .nextTab), previous: shortcuts.binding(for: .previousTab)
        )
        _ = context.direction(
            for: key(.command, code: 50), ownPID: 1, frontPID: 2, visiblePIDs: [3],
            next: shortcuts.binding(for: .nextTab), previous: shortcuts.binding(for: .previousTab)
        )
        if context.direction(
            for: key(), ownPID: 1, frontPID: 2, visiblePIDs: [3],
            next: shortcuts.binding(for: .nextTab), previous: shortcuts.binding(for: .previousTab)
        ) != nil {
            failures.append("switching windows within the same application retained a stale shortcut context")
        }
        context.reset()
        let workspaceKey = key([.control, .option])
        if WorkspaceShortcutContext.workspaceDirection(
            for: workspaceKey, ownPID: 1, frontPID: 2, managedPIDs: [2],
            previous: shortcuts.binding(for: .previousWorkspace), next: shortcuts.binding(for: .nextWorkspace)
        ) != 1
            || WorkspaceShortcutContext.workspaceDirection(
                for: key([.control, .option, .shift, .capsLock]),
                ownPID: 1,
                frontPID: 1,
                managedPIDs: [],
                previous: shortcuts.binding(for: .previousWorkspace),
                next: shortcuts.binding(for: .nextWorkspace)
            ) != -1
        {
            failures.append("Control Option Tab did not switch workspaces from WindowDock or a workspace window")
        }
        if WorkspaceShortcutContext.workspaceDirection(
            for: workspaceKey, ownPID: 1, frontPID: 9, managedPIDs: [2],
            previous: shortcuts.binding(for: .previousWorkspace), next: shortcuts.binding(for: .nextWorkspace)
        )
            != nil
            || WorkspaceShortcutContext.workspaceDirection(
                for: key(),
                ownPID: 1,
                frontPID: 2,
                managedPIDs: [2],
                previous: shortcuts.binding(for: .previousWorkspace),
                next: shortcuts.binding(for: .nextWorkspace)
            ) != nil
            || context.direction(
                for: workspaceKey, ownPID: 1, frontPID: 2, visiblePIDs: [2],
                next: shortcuts.binding(for: .nextTab), previous: shortcuts.binding(for: .previousTab)
            ) != nil
        {
            failures.append("workspace and tab switching shortcuts overlapped or fired from an unrelated app")
        }
        if WorkspaceShortcutContext.numberedTab(
            for: key([.control, .shift], code: 18, characters: "1"), ownPID: 1, frontPID: 2,
            visiblePIDs: [2], configuration: shortcuts
        ) != 1
            || WorkspaceShortcutContext.numberedTab(
                for: key([.control, .shift], code: 25, characters: "9"), ownPID: 1, frontPID: 2,
                visiblePIDs: [2], configuration: shortcuts
            ) != 9
            || WorkspaceShortcutContext.numberedTab(
                for: key([.control, .shift], code: 29, characters: "0"), ownPID: 1, frontPID: 2,
                visiblePIDs: [2], configuration: shortcuts
            ) != 10
            || WorkspaceShortcutContext.numberedTab(
                for: key([.command, .shift], code: 18, characters: "1"), ownPID: 1, frontPID: 2,
                visiblePIDs: [2], configuration: shortcuts
            ) != nil
            || WorkspaceShortcutContext.numberedTab(
                for: key([.control, .option], code: 18, characters: "1"), ownPID: 1, frontPID: 2,
                visiblePIDs: [2], configuration: shortcuts
            ) != nil
            || WorkspaceShortcutContext.numberedTab(
                for: key([.control, .shift], code: 18, characters: "1"), ownPID: 1, frontPID: 9,
                visiblePIDs: [2], configuration: shortcuts
            ) != nil
        {
            failures.append("Control Shift number mapping accepted a conflicting modifier or unrelated app")
        }
        if WorkspaceShortcutContext.paneDirection(
            for: key([.command, .control, .option, .shift], code: 123), ownPID: 1, frontPID: 2,
            visiblePIDs: [2], previous: shortcuts.binding(for: .previousPane),
            next: shortcuts.binding(for: .nextPane)
        ) != -1
            || WorkspaceShortcutContext.paneDirection(
                for: key([.command, .control, .option, .shift], code: 124), ownPID: 1, frontPID: 1,
                visiblePIDs: [], previous: shortcuts.binding(for: .previousPane),
                next: shortcuts.binding(for: .nextPane)
            ) != 1
            || WorkspaceShortcutContext.paneDirection(
                for: key([.command, .control, .option], code: 123), ownPID: 1, frontPID: 2,
                visiblePIDs: [2], previous: shortcuts.binding(for: .previousPane),
                next: shortcuts.binding(for: .nextPane)
            ) != nil
            || WorkspaceShortcutContext.paneDirection(
                for: key([.command, .control, .option, .shift], code: 123), ownPID: 1, frontPID: 9,
                visiblePIDs: [2], previous: shortcuts.binding(for: .previousPane),
                next: shortcuts.binding(for: .nextPane)
            ) != nil
        {
            failures.append("pane shortcuts did not require the exact chord from a workspace window")
        }
        if !WorkspaceShortcutContext.previouslyUsedTab(
            for: key([.control, .shift], code: 51, characters: "\u{7F}"), ownPID: 1, frontPID: 2, visiblePIDs: [2],
            binding: shortcuts.binding(for: .previousUsedTab)
        )
            || WorkspaceShortcutContext.previouslyUsedTab(
                for: key([.control, .shift], code: 29, characters: ")"), ownPID: 1, frontPID: 2, visiblePIDs: [2],
                binding: shortcuts.binding(for: .previousUsedTab)
            )
            || WorkspaceShortcutContext.previouslyUsedTab(
                for: key([.command, .shift], code: 51, characters: "\u{7F}"), ownPID: 1, frontPID: 2, visiblePIDs: [2],
                binding: shortcuts.binding(for: .previousUsedTab)
            )
            || WorkspaceShortcutContext.previouslyUsedTab(
                for: key([.control, .shift], code: 51, characters: "\u{7F}"), ownPID: 1, frontPID: 9, visiblePIDs: [2],
                binding: shortcuts.binding(for: .previousUsedTab)
            )
        {
            failures.append("Control Shift Delete did not match only the previously-used-tab shortcut")
        }

        let (session, model) = fixture(registering: [])
        let candidate = WindowCandidate(element: model.windows[0].element, application: .current, title: "Dragged")
        let original = model.windows[0].originalFrame
        model.windows[0].frame.origin.x += 120
        session.add(candidate, originalFrame: original)
        session.add(candidate, originalFrame: original)
        if session.windows.count != 1 || !session.remove(session.windows[0].id) || model.windows[0].frame != original {
            failures.append("drag registration duplicated a tab or restored the post-drag rather than pre-drag frame")
        }
        let (sorting, _) = fixture(registering: [0, 1, 2])
        let sortEntries = sorting.tabEntries
        let sortKeys = [sortEntries[0]: "B", sortEntries[1]: "A", sortEntries[2]: "A"]
        sorting.sortTabEntries { sortKeys[$0]! }
        if sorting.tabEntries != [sortEntries[1], sortEntries[2], sortEntries[0]] {
            failures.append("tab sorting did not order by key while keeping ties in their existing order")
        }
        let (pinning, _) = fixture(registering: [0, 1, 2])
        let pinEntries = pinning.tabEntries
        pinning.setTabPinned(true, for: pinEntries[1])
        if pinning.tabEntries.first != pinEntries[1] || !pinning.isTabPinned(pinEntries[1]) {
            failures.append("pinning a tab did not move it to the front of the tab bar")
        }
        let pinSortKeys = [pinEntries[0]: "A", pinEntries[1]: "Z", pinEntries[2]: "B"]
        pinning.sortTabEntries { pinSortKeys[$0]! }
        if pinning.tabEntries != [pinEntries[1], pinEntries[0], pinEntries[2]] {
            failures.append("sorting tabs did not keep pinned tabs ahead of unpinned tabs")
        }
        pinning.setTabPinned(false, for: pinEntries[1])
        if pinning.isTabPinned(pinEntries[1]) {
            failures.append("unpinning a tab did not clear its pinned state")
        }
        let (frontPinning, frontPinningModel) = fixture()
        let frontEntry = frontPinning.tabEntries[0]
        var changesBeforePin = frontPinningModel.changeCount
        frontPinning.setTabPinned(true, for: frontEntry)
        if frontPinningModel.changeCount == changesBeforePin {
            failures.append("pinning the first tab did not notify the UI when its order stayed unchanged")
        }
        changesBeforePin = frontPinningModel.changeCount
        frontPinning.setTabPinned(false, for: frontEntry)
        if frontPinningModel.changeCount == changesBeforePin {
            failures.append("unpinning the first tab did not notify the UI when its order stayed unchanged")
        }
        let (paneCycling, _) = fixture(registering: [0, 1])
        paneCycling.setSplit(true, layout: .sideBySide)
        paneCycling.moveWindow(paneCycling.tabEntries[1], toCell: 1)
        paneCycling.activateCell(0)
        let firstPaneID = paneCycling.selectedID
        let nextPaneID = paneCycling.activateAdjacentPane(1)
        let nextPaneCell = paneCycling.activeCell
        let previousPaneID = paneCycling.activateAdjacentPane(-1)
        if nextPaneID == nil || nextPaneCell != 1 || previousPaneID != firstPaneID
            || paneCycling.activeCell != 0
        {
            failures.append("adjacent-pane shortcuts did not cycle through occupied panes in either direction")
        }
        let (singlePane, _) = fixture(registering: [0])
        if singlePane.activateAdjacentPane(1) != nil {
            failures.append("pane switching was handled in a single-pane workspace")
        }
        let transferModel = Model()
        let (transferSource, _) = fixture(registering: [0], sharedModel: transferModel)
        let (destination, _) = fixture(registering: [3], sharedModel: transferModel)
        let transferID = transferSource.windows[0].id
        transferSource.setTabPinned(true, for: transferID)
        if !transferSource.transferWindow(transferID, to: destination) || !destination.isTabPinned(transferID) {
            failures.append("transferring a pinned tab did not preserve its pin in the destination")
        }
        return failures
    }

    private static func checkKeyboardShortcutSettingsWindow() -> [String] {
        let windowsBefore = Set(NSApp.windows.map(ObjectIdentifier.init))
        var savedConfiguration: KeyboardShortcutConfiguration?
        let settings = KeyboardShortcutSettingsWindow(configuration: .defaults) {
            savedConfiguration = $0
        }
        settings.show()
        guard let window = NSApp.windows.first(where: { !windowsBefore.contains(ObjectIdentifier($0)) }) else {
            return ["keyboard shortcut settings did not open a window"]
        }
        defer { window.close() }
        let recorders = descendants(of: window.contentView).compactMap { $0 as? ShortcutRecorderField }
        guard window.isVisible, recorders.count == KeyboardShortcutAction.allCases.count else {
            return ["keyboard shortcut settings did not show a recorder for every action"]
        }
        guard recorders.allSatisfy({ $0.frame.width >= 180 && $0.frame.height >= 24 }) else {
            return ["keyboard shortcut recorder frames were invalid: \(recorders.map(\.frame))"]
        }
        guard let nextTab = recorders
            .first(where: { $0.identifier?.rawValue == KeyboardShortcutAction.nextTab.rawValue }),
            let click = NSEvent.mouseEvent(
                with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            ),
            let key = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "b",
                charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11
            )
        else { return ["keyboard shortcut recorder was missing or could not create test events"] }
        nextTab.mouseDown(with: click)
        guard ShortcutRecorderField.capture(key, firstResponder: window.firstResponder),
              savedConfiguration?.binding(for: .nextTab)?.matches(keyCode: 11, modifiers: .option) == true
        else { return ["recording a key did not update and save its shortcut"] }
        let views = descendants(of: window.contentView)
        guard let stepper = views.compactMap({ $0 as? NSStepper }).first,
              let field = views.compactMap({ $0 as? NSTextField }).first(where: { $0.formatter != nil }),
              let toggle = views.compactMap({ $0 as? NSButton })
                  .first(where: { $0.title == L("押し続けると他のタブのサムネイルを表示") }),
              toggle.state == .on, abs(field.doubleValue - 0.4) < 0.001,
              window.contentView.map({ $0.bounds.contains(toggle.convert(toggle.bounds, to: $0)) }) == true,
              window.contentView.map({ $0.bounds.contains(stepper.convert(stepper.bounds, to: $0)) }) == true
        else { return ["thumbnail settings were missing, clipped or not at their defaults (on, 0.4 s)"] }
        stepper.doubleValue = 0.5
        _ = stepper.sendAction(stepper.action, to: stepper.target)
        guard abs((savedConfiguration?.tabOverviewDelay ?? 0) - 0.5) < 0.001, abs(field.doubleValue - 0.5) < 0.001
        else { return ["the thumbnail delay stepper did not save 0.5 s"] }
        toggle.performClick(nil)
        guard savedConfiguration?.showTabOverview == false, !stepper.isEnabled, !field.isEnabled
        else { return ["turning off thumbnails did not save it and disable the delay"] }
        return []
    }

    private static func checkMouseGestureSettingsWindow() -> [String] {
        let windowsBefore = Set(NSApp.windows.map(ObjectIdentifier.init))
        var saved: MouseGestureConfiguration?
        let settings = MouseGestureSettingsWindow(configuration: .defaults) { saved = $0 }
        settings.show()
        guard let window = NSApp.windows.first(where: { !windowsBefore.contains(ObjectIdentifier($0)) }) else {
            return ["mouse gesture settings did not open a window"]
        }
        defer { window.close() }
        let views = descendants(of: window.contentView)
        let popups = views.compactMap { $0 as? NSPopUpButton }
        let checkboxes = views.compactMap { $0 as? NSButton }.filter { !($0 is NSPopUpButton) }
        func popup(_ action: MouseGestureAction) -> NSPopUpButton? {
            popups.first { $0.identifier?.rawValue == action.rawValue }
        }
        func checkbox(_ action: MouseGestureAction) -> NSButton? {
            checkboxes.first { $0.identifier?.rawValue == action.rawValue }
        }
        let paneActions: [MouseGestureAction] = [
            .splitPaneHorizontally, .splitPaneVertically, .unsplitPanes, .togglePanePin, .toggleTabPin,
        ]
        func choose(_ gesture: MouseGesture, for action: MouseGestureAction) {
            guard let popup = popup(action), let index = MouseGesture.all.firstIndex(of: gesture) else { return }
            popup.selectItem(withTag: index)
            _ = popup.sendAction(popup.action, to: popup.target)
        }
        let status = views.compactMap { $0 as? NSTextField }
            .first { $0.identifier == MouseGestureSettingsWindow.statusIdentifier }
        guard window.isVisible, let status,
              let master = checkboxes.first(where: { $0.identifier == MouseGestureSettingsWindow.enableIdentifier }),
              popups.count == MouseGestureAction.allCases.count,
              MouseGestureAction.allCases.allSatisfy({ checkbox($0) != nil && popup($0) != nil }),
              popups.allSatisfy({ $0.numberOfItems == MouseGesture.all.count })
        else { return ["mouse gesture settings did not show a checkbox and every gesture for every action"] }
        guard let document = popups.first?.enclosingScrollView, popups.allSatisfy({
            let frame = $0.convert($0.bounds, to: document.documentView)
            return frame.width >= 200 && frame.minX >= 0 && frame.maxX <= document.contentSize.width
        })
        else { return ["mouse gesture popups were narrow or clipped: \(popups.map(\.frame))"] }

        guard master.state == .off, popup(.nextTab)?.titleOfSelectedItem == "→",
              checkbox(.releaseTab)?.state == .off, popup(.releaseTab)?.isEnabled == false,
              paneActions.allSatisfy({
                  checkbox($0)?.state == .off && popup($0)?.isEnabled == false && popup($0)?.selectedItem == nil
              })
        else { return ["mouse gesture settings did not start at the defaults"] }
        master.performClick(nil)
        guard saved?.isEnabled == true else { return ["turning mouse gestures on was not saved"] }

        let right = MouseGesture([.right])!
        let rightItem = popup(.previousTab)?.item(at: MouseGesture.all.firstIndex(of: right)!)
        guard rightItem?.isEnabled == false, rightItem?.title.contains(MouseGestureMonitor.title(of: .nextTab)) == true
        else { return ["→ was not marked as taken by Next Tab: \(String(describing: rightItem?.title))"] }
        choose(right, for: .previousTab)
        guard saved?.gesture(for: .previousTab) == MouseGesture([.left]), !status.stringValue.isEmpty,
              popup(.previousTab)?.titleOfSelectedItem == "←"
        else { return ["choosing a taken gesture was not rejected: \(status.stringValue)"] }

        let downRight = MouseGesture([.down, .right])!
        choose(downRight, for: .nextTab)
        guard saved?.gesture(for: .nextTab) == downRight, status.stringValue.isEmpty,
              popup(.previousTab)?.item(at: MouseGesture.all.firstIndex(of: right)!)?.isEnabled == true
        else { return ["moving Next Tab to ↓→ was not saved or did not free →"] }

        checkbox(.releaseTab)?.performClick(nil)
        guard let release = saved?.gesture(for: .releaseTab),
              saved?.conflictingAction(for: release, excluding: .releaseTab) == nil,
              popup(.releaseTab)?.isEnabled == true, popup(.releaseTab)?.titleOfSelectedItem == release.symbol
        else { return ["turning on Release Tab did not give it a free gesture: \(String(describing: saved))"] }

        let paneStrokes: [[MouseGestureDirection]] = [
            [.left, .up], [.left, .down], [.left, .right], [.right, .up], [.right, .down],
        ]
        for (action, strokes) in zip(paneActions, paneStrokes) {
            checkbox(action)?.performClick(nil)
            let gesture = MouseGesture(strokes)!
            choose(gesture, for: action)
            guard saved?.action(for: gesture.strokes) == action, checkbox(action)?.state == .on,
                  popup(action)?.isEnabled == true, popup(action)?.titleOfSelectedItem == gesture.symbol,
                  status.stringValue.isEmpty
            else { return ["assigning a gesture to \(action) was not saved or shown in the settings"] }
        }

        guard let reset = checkboxes.first(where: { $0.title == L("デフォルトに戻す") }) else {
            return ["mouse gesture settings had no reset button"]
        }
        reset.performClick(nil)
        var expected = MouseGestureConfiguration.defaults
        expected.isEnabled = true
        guard saved == expected, checkbox(.releaseTab)?.state == .off, popup(.nextTab)?.titleOfSelectedItem == "→",
              paneActions.allSatisfy({
                  checkbox($0)?.state == .off && popup($0)?.isEnabled == false && popup($0)?.selectedItem == nil
              })
        else { return ["resetting mouse gestures did not restore the defaults: \(String(describing: saved))"] }
        return []
    }

    private static func descendants(of view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap(descendants(of:))
    }

    static func runShortcutChecks() -> [String] { checkInput() }

    private static func checkSplitSelection(layout: WorkspaceSplitLayout) -> [String] {
        var failures: [String] = []
        let (session, model) = fixture()
        let ids = session.windows.map(\.id)
        let full = model.target
        func configure(_ model: Model, for layout: WorkspaceSplitLayout) {
            model.target = full
            if layout == .sideBySide {
                model.target.size.width = 444
                model.rightTarget = CGRect(x: full.minX + 450, y: full.minY, width: 450, height: full.height)
            } else {
                model.target.size.height = 294
                model.rightTarget = CGRect(x: full.minX, y: full.minY + 300, width: full.width, height: 300)
            }
        }
        configure(model, for: layout)
        session.setSplit(true, layout: layout)
        if session.primaryID != ids[2] || session.secondaryID != ids[0] || model.windows[2].frame != model.target
            || model.windows[0].frame != model.rightTarget || Set(model.paneFrames.keys) != Set([ids[2], ids[0]])
        {
            failures.append("split did not display two distinct windows in their pane frames")
        }
        model.operations.removeAll()
        session.focusVisibleWindow(ids[0])
        if session.selectedID != ids[0] || session.primaryID != ids[2] || !model.operations.isEmpty {
            failures.append("focusing the right pane moved windows or changed pane assignments")
        }
        session.select(ids[1])
        if session.primaryID != ids[2] || session.secondaryID != ids[1] || model.windows[1].frame != model.rightTarget
            || model.windows[2].frame != model.target
        {
            failures.append("selecting a hidden tab did not replace only the active right pane")
        }
        let other: WorkspaceSplitLayout = layout == .sideBySide ? .stacked : .sideBySide
        configure(model, for: other)
        session.setSplit(true, layout: other)
        if session.primaryID != ids[2] || session.secondaryID != ids[1] || session.selectedID != ids[1]
            || session.splitLayout != other || model.windows[2].frame != model.target
            || model.windows[1].frame != model.rightTarget
        {
            failures.append("changing split orientation lost the displayed windows or the active pane")
        }
        configure(model, for: layout)
        session.setSplit(true, layout: layout)
        model.operations.removeAll()
        session.select(ids[2])
        if model.operations != [.raise(1), .raise(2)] || session.secondaryID != ids[1] {
            failures.append("selecting a displayed tab resized it or swapped the visible panes")
        }
        session.cycle(1)
        if session.primaryID != ids[0] || session.secondaryID != ids[1] || model.windows[0].frame != model.target
            || model.windows[1].frame != model.rightTarget
        {
            failures.append("tab cycling did not replace the active left pane independently")
        }
        model.target.origin.y += 40
        model.rightTarget.origin.y += 40
        session.sync()
        if model.windows[0].frame != model.target || model.windows[1].frame != model.rightTarget
            || model.windows[2].frame != model.target
        {
            failures.append("workspace movement did not preserve both pane stacks")
        }
        model.failedMoves.insert(1)
        model.target.origin.x += 20
        model.rightTarget.origin.x += 20
        session.sync()
        if Set(model.paneFrames.keys) != Set([ids[0]]) || model.notices.last?.needsAttention != true {
            failures.append("one failed pane movement did not mask only that pane and report its error")
        }
        model.failedMoves.remove(1)
        session.sync()
        if Set(model.paneFrames.keys) != Set([ids[0], ids[1]]) {
            failures.append("failed split pane did not recover independently")
        }
        session.suspend()
        session.resume()
        if model.windows.prefix(3).contains(where: { $0.minimized }) || model.windows[0].frame != model.target
            || model.windows[1].frame != model.rightTarget
        {
            failures.append("split suspension/resume lost a visible pane or its geometry")
        }
        model.target = full
        session.focusVisibleWindow(ids[1])
        session.setSplit(false)
        if session.primaryID != ids[1] || session.isSplit
            || model.windows.prefix(3).contains(where: { $0.frame != full })
            || Set(model.paneFrames.keys) != Set([ids[1]])
        {
            failures.append("disabling split did not expand the active pane and reunite the stack")
        }
        configure(model, for: layout)
        session.setSplit(true, layout: layout)
        if !session.remove(ids[1]) || session.primaryID != ids[2] || session.secondaryID != ids[0] {
            failures.append("removing a visible pane did not fill it from a hidden tab")
        }
        model.target = full
        if !session.remove(ids[2]) || session.isSplit || session.primaryID != ids[0] || model.windows[0].frame != full {
            failures.append("removing down to one tab did not automatically collapse split")
        }
        if !session.remove(ids[0]) || session.primaryID != nil || session.selectedID != nil || !model.paneFrames.isEmpty
        {
            failures.append("removing the final split tab left a stale pane or aperture")
        }
        let (rightSession, rightModel) = fixture()
        let rightIDs = rightSession.windows.map(\.id)
        configure(rightModel, for: layout)
        rightSession.setSplit(true, layout: layout)
        if !rightSession.remove(rightIDs[0]) || rightSession.primaryID != rightIDs[2]
            || rightSession.secondaryID != rightIDs[1] || rightSession.selectedID != rightIDs[2]
        {
            failures.append("removing the inactive right pane changed the active left pane")
        }
        rightSession.focusVisibleWindow(rightIDs[1])
        let addedCandidate = WindowCandidate(
            element: rightModel.windows[3].element, application: .current, title: "New right tab"
        )
        rightSession.add(addedCandidate)
        if rightSession.primaryID != rightIDs[2]
            || rightSession.selected?.candidate.isSameWindow(as: addedCandidate) != true
            || rightSession.secondaryID != rightSession.selectedID
            || rightModel.windows[3].frame != rightModel.rightTarget || rightModel.windows[2].frame != rightModel.target
        {
            failures.append("adding a tab to the active right pane displaced the left pane")
        }
        return failures.map { "\(layout): \($0)" }
    }

    private static func checkBatchAddition() -> [String] {
        var failures: [String] = []
        let (session, model) = fixture(registering: [])
        let candidates = model.windows.map {
            WindowCandidate(element: $0.element, application: .current, title: "Batch")
        }
        session.add([candidates[0], candidates[2], candidates[0], candidates[1]])
        if session.windows.count != 3 || session.selected?.candidate.isSameWindow(as: candidates[1]) != true
            || model.changeCount != 1
            || model.operations.filter({
                if case .raise = $0 { return true }
                return false
            }) != [.raise(1)] || model.windows.prefix(3).contains(where: { $0.minimized || $0.frame != model.target })
        {
            failures.append("batch addition did not register unique windows and present only the final tab")
        }
        if !session.restoreAll().isEmpty
            || model.windows.prefix(3).contains(where: {
                $0.frame != $0.originalFrame || $0.minimized != $0.originallyMinimized
            })
        {
            failures.append("batch addition did not preserve original window states")
        }

        let (partial, partialModel) = fixture(registering: [])
        partialModel.failedRegistrations.insert(1)
        let partialCandidates = partialModel.windows.map {
            WindowCandidate(element: $0.element, application: .current, title: "Partial batch")
        }
        partial.add(Array(partialCandidates.prefix(3)))
        if partial.windows.count != 2 || partialModel.changeCount != 1
            || partial.selected?.candidate.isSameWindow(as: partialCandidates[2]) != true
            || partialModel.notices.last?.needsAttention != true
            || partialModel.windows[1].frame != partialModel.windows[1].originalFrame
        {
            failures.append("partial batch failure blocked valid windows, modified a rejected window or lost its error")
        }
        return failures
    }

    private static func checkPartialFailures() -> [String] {
        var failures: [String] = []
        let (session, model) = fixture()
        model.failedMoves.insert(1)
        model.target.origin.x += 50
        session.sync()
        if model.windows[0].frame != model.target || model.windows[2].frame != model.target
            || model.notices.last?.needsAttention != true
            || model.notices.last?.text.contains("Injected window operation failure") != true
        {
            failures.append("one failed background move blocked the other tabs or failed silently")
        }
        model.failedMoves.remove(1)
        session.sync()
        if model.windows[1].frame != model.target || model.operations.last != .raise(2) {
            failures.append("failed background alignment was not retried beneath the selected window")
        }
        model.failedMoves.insert(2)
        model.target.origin.y += 30
        session.sync()
        if model.presentedFrames.last != .some(nil) || model.notices.last?.needsAttention != true {
            failures.append("failed selected-window movement left a stale transparent aperture")
        }
        model.failedMoves.remove(2)
        session.sync()
        if model.presentedFrames.last != .some(model.target) {
            failures.append("selected-window alignment did not recover after an error")
        }
        model.failedMinimizations.insert(0)
        session.suspend()
        if !model.windows[1].minimized || !model.windows[2].minimized || model.notices.last?.needsAttention != true {
            failures.append("one failed minimization blocked suspension of the remaining stack")
        }
        model.failedMinimizations.remove(0)
        session.resume()
        if model.windows.prefix(3).contains(where: { $0.minimized }) {
            failures.append("partial suspension could not be resumed")
        }
        return failures
    }

    static func runLiveWindowMoverChecks() -> [String] {
        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private var stored: [CGFloat] = []

            func append(_ value: CGFloat) {
                lock.lock()
                stored.append(value)
                lock.unlock()
            }

            var values: [CGFloat] {
                lock.lock()
                defer { lock.unlock() }
                return stored
            }
        }

        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let recorder = Recorder()
        let mover = LiveWindowMover(setPosition: { _, position in
            if position.x == 1 {
                started.signal()
                _ = release.wait(timeout: .now() + 1)
            }
            recorder.append(position.x)
        })
        let element = AXUIElementCreateSystemWide()
        let generation = mover.beginGeneration()
        mover.submit(
            processID: 1, windowID: 1, element: element, position: CGPoint(x: 1, y: 0),
            generation: generation, completion: { _ in }
        )
        mover.startPendingWrites()
        guard started.wait(timeout: .now() + 1) == .success else {
            release.signal()
            return ["live window mover did not start its first write"]
        }
        mover.submit(
            processID: 1, windowID: 1, element: element, position: CGPoint(x: 2, y: 0),
            generation: generation, completion: { _ in }
        )
        mover.submit(
            processID: 1, windowID: 1, element: element, position: CGPoint(x: 3, y: 0),
            generation: generation, completion: { _ in }
        )
        release.signal()
        guard mover.waitUntilIdle(timeout: 1) else { return ["live window mover did not drain its queue"] }
        let nextGeneration = mover.beginGeneration()
        mover.submit(
            processID: 1, windowID: 1, element: element, position: CGPoint(x: 4, y: 0),
            generation: nextGeneration, completion: { _ in }
        )
        mover.advanceGeneration()
        mover.startPendingWrites()
        guard mover.waitUntilIdle(timeout: 1) else { return ["live window mover did not cancel its stale request"] }
        return recorder.values == [1, 3] ? [] : ["live window mover did not coalesce or invalidate positions"]
    }
}
