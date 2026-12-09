import AppKit
import Combine
import WindowDockCore

struct WindowSearchItem {
    enum Kind {
        case tab(String), window, runningApp, stoppedApp

        var category: String {
            switch self {
            case .tab: L("登録済みのタブ")
            case .window: L("未登録のウィンドウ")
            case .runningApp: L("起動中のアプリ")
            case .stoppedApp: L("未起動のアプリ")
            }
        }

        var actionTitle: String {
            switch self {
            case .tab: L("切り替え")
            case .window: L("追加")
            case .runningApp: L("新規ウィンドウ")
            case .stoppedApp: L("開く")
            }
        }
    }

    let title: String
    let kind: Kind
    let select: () -> Void

    var label: String {
        switch kind {
        case let .tab(workspace): "\(title)  —  \(workspace)"
        case .runningApp: L("%@ — 新規ウィンドウを開く", title)
        default: title
        }
    }

    var categorizedLabel: String { "\(kind.category): \(label)" }

    func matches(_ query: WindowSearchQuery) -> Bool {
        if case let .tab(workspace) = kind { return query.matches("\(title) \(workspace)") }
        return query.matches(title)
    }

    static func additionalEntries(
        windows: [WindowCandidate], apps: [LauncherApplication], running: [NSRunningApplication],
        choose: @escaping (WindowCandidate) -> Void, launch: @escaping (URL) -> Void
    ) -> [Self] {
        let runningIDs = Set(running.compactMap(\.bundleIdentifier))
        let runningURLs = Set(running.compactMap { $0.bundleURL?.standardizedFileURL })
        return windows.map { window in Self(title: window.label, kind: .window) { choose(window) } }
            + apps.map { app in
                let isRunning = runningURLs.contains(app.url.standardizedFileURL)
                    || app.bundleIdentifier.map(runningIDs.contains) == true
                return Self(title: app.name, kind: isRunning ? .runningApp : .stoppedApp) { launch(app.url) }
            }
    }

    @MainActor
    static func entries(
        for session: WindowSession, workspaceName: String, onSelect: @escaping (UUID) -> Void
    ) -> [Self] {
        let windows = session.tabIDs.compactMap { id -> Self? in
            guard let window = session.managedByID[id] else { return nil }
            return Self(title: window.tabLabel, kind: .tab(workspaceName)) {
                onSelect(id)
            }
        }
        let groups = session.tabEntries.compactMap { id -> Self? in
            guard session.isPaneGroup(id) else { return nil }
            let titles = session.groupMembers(id).compactMap { session.managedByID[$0]?.tabLabel }
            guard !titles.isEmpty else { return nil }
            let title = (session.customTabName(for: id).map { $0 + " · " } ?? "")
                + L("まとめたタブ") + " · " + titles.joined(separator: " | ")
            return Self(title: title, kind: .tab(workspaceName)) {
                onSelect(id)
            }
        }
        return windows + groups
    }
}

@MainActor
final class TabSearchPanel: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    struct ExpandedSearch {
        let access: WindowAccessClient
        let isAvailable: (WindowCandidate) -> Bool
        let choose: (WindowCandidate) -> Void
        let launch: (URL) -> Void
        var applications: () async -> [LauncherApplication] = InstalledApplications.load
    }

    private let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 620, height: 420),
        styleMask: [.titled, .closable],
        backing: .buffered,
        defer: false
    )
    private let searchField = NSSearchField()
    private let table = NSTableView()
    private let selectButton = NSButton(title: L("切り替え"), target: nil, action: nil)
    private let items: [WindowSearchItem]
    private let expanded: ExpandedSearch?
    private let status = NSTextField(wrappingLabelWithString: "")
    private var loadTask: Task<Void, Never>?
    private var runningObservation: AnyCancellable?
    private var additionalItems: [WindowSearchItem] = []
    private var filteredItems: [WindowSearchItem]
    private var pendingSelection: WindowSearchItem?

    var filteredResultCount: Int { filteredItems.count }

    init(items: [WindowSearchItem], expanded: ExpandedSearch? = nil) {
        self.items = items
        self.expanded = expanded
        filteredItems = items
        super.init()
        panel.title = L("ウィンドウを検索")
        searchField.placeholderString = L("アプリ名、ウィンドウ名、ワークスペース名で検索")
        searchField.target = self
        searchField.action = #selector(searchChanged)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("window"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 32
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(selectCurrent)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        selectButton.target = self
        selectButton.action = #selector(selectCurrent)
        selectButton.keyEquivalent = "\r"
        let cancelButton = NSButton(title: L("キャンセル"), target: self, action: #selector(cancel))
        cancelButton.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [cancelButton, selectButton])
        buttons.spacing = 12
        let content = NSStackView(views: [searchField, scroll, status, buttons])
        status.isHidden = expanded == nil
        status.textColor = .secondaryLabelColor
        content.orientation = .vertical
        content.alignment = .trailing
        content.spacing = 12
        content.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView!.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: panel.contentView!.leadingAnchor, constant: 18),
            content.trailingAnchor.constraint(equalTo: panel.contentView!.trailingAnchor, constant: -18),
            content.topAnchor.constraint(equalTo: panel.contentView!.topAnchor, constant: 18),
            content.bottomAnchor.constraint(equalTo: panel.contentView!.bottomAnchor, constant: -18),
            searchField.widthAnchor.constraint(equalTo: content.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: content.widthAnchor),
            status.widthAnchor.constraint(equalTo: content.widthAnchor),
        ])
        filterResults(for: "")
    }

    func present(on window: NSWindow, completion: @escaping (WindowSearchItem?) -> Void) {
        pendingSelection = nil
        window.beginSheet(panel) { [weak self] _ in
            guard let self else { return }
            self.loadTask?.cancel()
            self.runningObservation = nil
            let selected = self.pendingSelection
            self.pendingSelection = nil
            // AppKit still reports the sheet as attached inside its completion handler.
            DispatchQueue.main.async { completion(selected) }
        }
        panel.makeFirstResponder(searchField)
        if let expanded { loadAdditionalItems(expanded) }
    }

    private func loadAdditionalItems(_ search: ExpandedSearch) {
        status.stringValue = L("ウィンドウとアプリを読み込み中…")
        loadTask = Task { [weak self] in
            async let apps = search.applications()
            let trusted = search.access.isTrusted()
            let scan = trusted
                ? await Task.detached(priority: .userInitiated, operation: search.access.scan).value : WindowScan()
            let installed = await apps
            guard !Task.isCancelled, let self else { return }
            status.stringValue = !trusted
                ? L("追加にはアクセシビリティ権限が必要です。システム設定で現在の WindowDock を許可してください。")
                : scan.failureNote
            status.isHidden = status.stringValue.isEmpty
            let windows = scan.windows.filter(search.isAvailable)
            runningObservation = NSWorkspace.shared.publisher(for: \.runningApplications)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] running in
                    guard let self else { return }
                    additionalItems = WindowSearchItem.additionalEntries(
                        windows: windows, apps: installed, running: running,
                        choose: search.choose, launch: search.launch
                    )
                    filterResults(for: searchField.stringValue, preservingSelection: true)
                }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { filteredItems.count }

    func tableViewSelectionDidChange(_ notification: Notification) {
        selectButton.isEnabled = table.selectedRow >= 0
        if filteredItems.indices.contains(table.selectedRow) {
            selectButton.title = filteredItems[table.selectedRow].kind.actionTitle
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let title = expanded == nil ? filteredItems[row].label : filteredItems[row].categorizedLabel
        let label = NSTextField(labelWithString: title)
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = title
        return label
    }

    func filterResults(for query: String, preservingSelection: Bool = false) {
        let previousRow = table.selectedRow
        let query = WindowSearchQuery(query)
        filteredItems = (items + additionalItems).filter { $0.matches(query) }
        table.reloadData()
        if !filteredItems.isEmpty {
            let row = preservingSelection && filteredItems.indices.contains(previousRow) ? previousRow : 0
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            selectButton.title = filteredItems[row].kind.actionTitle
        }
        selectButton.isEnabled = !filteredItems.isEmpty
    }

    @objc private func searchChanged() {
        filterResults(for: searchField.stringValue)
    }

    @objc private func selectCurrent() {
        guard filteredItems.indices.contains(table.selectedRow) else { return }
        pendingSelection = filteredItems[table.selectedRow]
        panel.sheetParent?.endSheet(panel, returnCode: .OK)
    }

    @objc private func cancel() {
        pendingSelection = nil
        panel.sheetParent?.endSheet(panel, returnCode: .cancel)
    }
}
