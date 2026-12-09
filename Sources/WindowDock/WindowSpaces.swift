import AppKit
import WindowDockCore

struct WindowSpaceSnapshot {
    var windows: [CGWindowID: Set<UInt64>]
    var shown: Set<UInt64>
    var shownFullScreenSpaces: Set<UInt64> = []

    /// Full-screen presentations are visible Spaces, but not desktops where a workspace can fit its windows.
    var shownDesktops: Set<UInt64> { shown.subtracting(shownFullScreenSpaces) }
}

extension WindowAccess {
    private typealias SpaceConnection = @convention(c) () -> Int32
    private typealias CopyWindowSpaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias CopyDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias CreateRemoteElement = @convention(c) (CFData) -> Unmanaged<AXUIElement>?
    private typealias MoveWindowsToSpace = @convention(c) (Int32, CFArray, UInt64) -> Void

    // Query-only SkyLight functions: AX and CGWindowIsOnscreen cannot distinguish another Space from a hidden window.
    private static let spaceQueries: (SpaceConnection, CopyWindowSpaces, CopyDisplaySpaces)? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let connection = dlsym(handle, "SLSMainConnectionID"),
              let windows = dlsym(handle, "SLSCopySpacesForWindows"),
              let displays = dlsym(handle, "SLSCopyManagedDisplaySpaces") else { return nil }
        return (
            unsafeBitCast(connection, to: SpaceConnection.self),
            unsafeBitCast(windows, to: CopyWindowSpaces.self),
            unsafeBitCast(displays, to: CopyDisplaySpaces.self)
        )
    }()

    static func spaceSnapshot(for ids: [CGWindowID]) throws -> WindowSpaceSnapshot {
        let operation = L("ウィンドウのデスクトップの取得")
        guard let (connection, copyWindows, copyDisplays) = spaceQueries else {
            throw WindowAccessError(operation: operation, code: .notImplemented)
        }
        let cid = connection()
        guard let displays = copyDisplays(cid)?.takeRetainedValue() as? [[String: Any]] else {
            throw WindowAccessError(operation: operation, code: .cannotComplete)
        }
        var shown: Set<UInt64> = []
        var fullScreen: Set<UInt64> = []
        for display in displays {
            guard let current = display["Current Space"] as? [String: Any],
                  let id = current["ManagedSpaceID"] as? NSNumber else {
                throw WindowAccessError(operation: operation, code: .cannotComplete)
            }
            shown.insert(id.uint64Value)
            if (current["type"] as? NSNumber)?.intValue == 4 { fullScreen.insert(id.uint64Value) }
        }
        var windows: [CGWindowID: Set<UInt64>] = [:]
        for id in Set(ids) {
            guard let spaces = copyWindows(cid, 7, [NSNumber(value: id)] as CFArray)?.takeRetainedValue() as? [NSNumber]
            else { throw WindowAccessError(operation: operation, code: .cannotComplete) }
            windows[id] = Set(spaces.map(\.uint64Value))
        }
        return WindowSpaceSnapshot(windows: windows, shown: shown, shownFullScreenSpaces: fullScreen)
    }

    static func moveWindowToSpace(_ window: NSWindow, spaceID: UInt64) throws {
        let operation = L("ワークスペースをデスクトップに配置")
        guard window.windowNumber > 0,
              let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let connectionSymbol = dlsym(handle, "SLSMainConnectionID"),
              let moveSymbol = dlsym(handle, "SLSMoveWindowsToManagedSpace")
        else { throw WindowAccessError(operation: operation, code: .notImplemented) }
        let connection = unsafeBitCast(connectionSymbol, to: SpaceConnection.self)()
        let move = unsafeBitCast(moveSymbol, to: MoveWindowsToSpace.self)
        move(connection, [NSNumber(value: window.windowNumber)] as CFArray, spaceID)
        guard try spaceSnapshot(for: [CGWindowID(window.windowNumber)]).windows[
            CGWindowID(window.windowNumber)
        ]?.contains(spaceID) == true
        else { throw WindowAccessError(operation: operation, code: .cannotComplete) }
    }

    // Accessibility lists only an app's windows on shown Spaces. An element made from the app's process and an
    // element number (as in a remote token) still reaches the others.
    private static let createRemoteElement: CreateRemoteElement? = {
        guard let handle = dlopen(nil, RTLD_LAZY), let symbol = dlsym(handle, "_AXUIElementCreateWithRemoteToken")
        else { return nil }
        return unsafeBitCast(symbol, to: CreateRemoteElement.self)
    }()

    /// The app's windows among `windows` that are on Spaces not shown, which `listed` (its `kAXWindowsAttribute`)
    /// leaves out. Looking for them takes at most half a second per app.
    static func otherSpaceWindows(
        of application: NSRunningApplication, among windows: [CGWindowID], listed: [AXUIElement]
    ) -> [AXUIElement] {
        let listedIDs = Set(listed.compactMap(windowID(of:)))
        let unlisted = windows.filter { !listedIDs.contains($0) }
        guard let createRemoteElement, !unlisted.isEmpty, let snapshot = try? spaceSnapshot(for: unlisted) else {
            return []
        }
        let targets = OtherSpaceWindowSearch.targets(
            windows: unlisted, listed: listedIDs, spaces: snapshot.windows, shown: snapshot.shown
        )
        guard !targets.isEmpty else { return [] }
        var token = Data(count: 20)
        token.replaceSubrange(0 ..< 4, with: withUnsafeBytes(of: application.processIdentifier) { Data($0) })
        token.replaceSubrange(8 ..< 12, with: withUnsafeBytes(of: Int32(0x636F_636F)) { Data($0) })
        let deadline = ProcessInfo.processInfo.systemUptime + 0.5
        let found = OtherSpaceWindowSearch.find(
            targets, limit: 100_000, isExpired: { ProcessInfo.processInfo.systemUptime > deadline }
        ) { number -> (element: AXUIElement, id: CGWindowID)? in
            token.replaceSubrange(12 ..< 20, with: withUnsafeBytes(of: number) { Data($0) })
            guard let element = createRemoteElement(token as CFData)?.takeRetainedValue() else { return nil }
            AXUIElementSetMessagingTimeout(element, 0.1)
            var role: CFTypeRef?
            // Any window ends the search for its number; `scan` keeps only the standard ones.
            guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success,
                  role as? String == kAXWindowRole, let id = windowID(of: element) else { return nil }
            return (element, id)
        }
        for element in found { AXUIElementSetMessagingTimeout(element, 0) }
        return found
    }
}
