//
//  BrowserView.swift
//  7zzUI
//
//  The archive browser: every entry, what it is, and what it cost to store.
//

import AppKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// What a browser window is opened on. Carries its own id so that opening
/// the same archive twice gives two windows rather than bringing back one
/// that may be deep inside a nested archive.
nonisolated struct BrowserTarget: Codable, Hashable, Sendable {
    var id = UUID()
    var url: URL
}

struct BrowserWindow: View {
    @State private var browser: ArchiveBrowser

    init(target: BrowserTarget, model: AppModel) {
        _browser = State(
            initialValue: ArchiveBrowser(
                url: target.url,
                preferences: model.preferences,
                queue: model.queue,
                interaction: model))
    }

    var body: some View {
        @Bindable var browser = browser

        Group {
            switch browser.phase {
            case .opening:
                ProgressView("Opening “\(browser.url.lastPathComponent)”…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let reason):
                ContentUnavailableView {
                    Label(
                        "Could not open “\(browser.url.lastPathComponent)”",
                        systemImage: "exclamationmark.triangle")
                } description: {
                    Text(reason)
                } actions: {
                    Button("Try Again") { Task { await browser.open() } }
                }
            case .ready:
                BrowserContent(browser: browser)
            }
        }
        .frame(minWidth: 640, minHeight: 360)
        .navigationTitle(browser.current?.title ?? browser.url.lastPathComponent)
        .navigationSubtitle(subtitle)
        .navigationDocument(browser.url)
        .sheet(item: $browser.passwordPrompt) { PasswordSheet(prompt: $0) }
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { browser.problem != nil },
                set: { if !$0 { browser.problem = nil } })
        ) {
            Button("OK", role: .cancel) { browser.problem = nil }
        } message: {
            Text(browser.problem ?? "")
        }
        .task { await browser.open() }
        .onDisappear { browser.close() }
    }

    private var subtitle: String {
        guard let level = browser.current else { return "" }
        let tree = level.tree
        var parts = [
            level.archive.formatName,
            Display.bytes(tree.totalSize),
        ]
        if let packed = tree.totalPackedSize, tree.totalSize > 0, packed > 0 {
            parts.append(String(localized: "\(Display.bytes(packed)) packed"))
        }
        return parts.joined(separator: " · ")
    }
}

struct BrowserActions {
    let canGoBack: Bool
    let canGoForward: Bool
    let canGoUp: Bool
    let canOpenSelection: Bool
    let canQuickLook: Bool
    let canEdit: Bool
    let hasSelection: Bool
    let hasSingleSelection: Bool
    let isBusy: Bool
    let isInspectorShown: Bool
    let isPathBarShown: Bool
    let isStatusBarShown: Bool
    let canIncreaseIconSize: Bool
    let canDecreaseIconSize: Bool
    let canResetIconSize: Bool

    let goBack: () -> Void
    let goForward: () -> Void
    let goUp: () -> Void
    let openSelection: () -> Void
    let quickLook: () -> Void
    let extract: () -> Void
    let addFiles: () -> Void
    let renameSelection: () -> Void
    let deleteSelection: () -> Void
    let copyPath: () -> Void
    let test: () -> Void
    let checksums: () -> Void
    let toggleInspector: () -> Void
    let togglePathBar: () -> Void
    let toggleStatusBar: () -> Void
    let increaseIconSize: () -> Void
    let decreaseIconSize: () -> Void
    let resetIconSize: () -> Void
}

private struct BrowserActionsKey: FocusedValueKey {
    typealias Value = BrowserActions
}

extension FocusedValues {
    var browserActions: BrowserActions? {
        get { self[BrowserActionsKey.self] }
        set { self[BrowserActionsKey.self] = newValue }
    }
}

private struct BrowserContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @Bindable var browser: ArchiveBrowser
    @SceneStorage("BrowserColumns.v3") private var columns = TableColumnCustomization<ArchiveNode>()
    private static let iconSizes: [Double] = [16, 24, 32]

    @AppStorage("BrowserShowInspector") private var showInspector = false
    @AppStorage("BrowserShowPathBar") private var showPathBar = false
    @AppStorage("BrowserShowStatusBar") private var showStatusBar = true
    @AppStorage("BrowserIconSize") private var iconSize: Double = 16
    @State private var expandedRoots: Set<ArchiveNode.ID> = []
    @State private var autoExpandedLevelID: ArchiveBrowser.Level.ID?
    @State private var renaming: ArchiveNode?
    @State private var isDropTargeted = false
    @FocusState private var tableFocused: Bool

    var body: some View {
        // The path and the status line are bars the table scrolls under,
        // not panes stacked beside it: see `edgeBar`.
        table
            .edgeBar(.bottom, isPresent: showPathBar || showStatusBar) {
                VStack(spacing: 0) {
                    Divider()
                    if showPathBar {
                        PathBar(browser: browser)
                    }
                    if showPathBar && showStatusBar {
                        Divider()
                    }
                    if showStatusBar {
                        StatusBar(browser: browser)
                    }
                }
                .background(.bar)
            }
            .inspector(isPresented: $showInspector) {
                BrowserInspectorView(browser: browser, onExtract: chooseDestinationAndExtract)
                    .inspectorColumnWidth(min: 220, ideal: 260, max: 360)
            }
            .searchable(text: $browser.searchText, placement: .toolbar, prompt: "Search")
            .quickLookPreview($browser.previewURL)
            .toolbar(id: "archive-browser") { toolbar }
            .sheet(item: $renaming) { node in
                RenameSheet(browser: browser, node: node)
            }
            .sheet(item: $browser.shownTestReport) { report in
                TestReportView(report: report) { browser.shownTestReport = nil }
            }
            .sheet(
                isPresented: Binding(
                    get: { browser.checksums != nil },
                    set: { if !$0 { browser.checksums = nil } })
            ) {
                if let checksums = browser.checksums {
                    ChecksumView(model: checksums) { browser.checksums = nil }
                        .frame(width: 820, height: 440)
                }
            }
            .focusedSceneValue(\.browserActions, makeActions())
            .onAppear {
                browser.undoManager = undoManager
                autoExpandSingleRootIfNeeded()
            }
            .onChange(of: undoManager) { browser.undoManager = undoManager }
            .onChange(of: browser.current?.id) { _, _ in
                // Node ids are sequential per tree, so a new level (nested
                // archive, reload after an edit) reuses them for other folders.
                expandedRoots = []
                autoExpandSingleRootIfNeeded()
            }
    }

    /// Where a drop, or Add Files…, puts things: into the one selected
    /// folder, or next to the one selected file, or the open folder.
    private var addTarget: ArchiveNode? {
        guard browser.selection.count == 1, let id = browser.selection.first,
            let node = browser.current?.tree.node(id)
        else { return browser.currentFolder }
        return node
    }

    private var addTargetName: String {
        guard let target = addTarget else { return String(localized: "the top of the archive") }
        let folder = target.isDirectory ? target.path : (target.path as NSString).deletingLastPathComponent
        return folder.isEmpty
            ? String(localized: "the top of the archive")
            : "“\((folder as NSString).lastPathComponent)”"
    }

    private var table: some View {
        Table(
            of: ArchiveNode.self, selection: $browser.selection,
            sortOrder: $browser.sortOrder, columnCustomization: $columns
        ) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { node in
                NameCell(node: node, showsPath: browser.isShowingMatches, iconSize: clampedIconSize)
            }
            .width(min: 180, ideal: 300)
            .customizationID("name")
            .disabledCustomizationBehavior(.visibility)

            // Finder's list view order: Name, Date Modified, Size, Kind.
            TableColumn("Date Modified", value: \.sortModified) { node in
                Text(node.modified.map(Display.modified) ?? "--")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .width(min: 120, ideal: 170)
            .customizationID("modified")

            TableColumn("Size", value: \.sortSize) { node in
                NumberCell(text: node.size.map(Display.bytes) ?? "--")
            }
            .width(min: 60, ideal: 80)
            .alignment(.trailing)
            .customizationID("size")

            TableColumn("Kind", value: \.kindDescription, comparator: .localizedStandard) { node in
                Text(node.kindDescription)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .width(min: 80, ideal: 140)
            .customizationID("kind")

            TableColumn("Packed", value: \.sortPackedSize) { node in
                NumberCell(text: node.packedSize.map(Display.bytes) ?? "--")
            }
            .width(min: 60, ideal: 80)
            .alignment(.trailing)
            .customizationID("packed")
            .defaultVisibility(.hidden)

            TableColumn("Ratio", value: \.sortRatio) { node in
                NumberCell(text: node.ratioDescription.isEmpty ? "--" : node.ratioDescription)
            }
            .width(min: 44, ideal: 52)
            .alignment(.trailing)
            .customizationID("ratio")
            .defaultVisibility(.hidden)

            TableColumn("Method", value: \.method, comparator: .localizedStandard) { node in
                Text(node.method.isEmpty ? "--" : node.method)
                    .foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 100)
            .customizationID("method")
            .defaultVisibility(.hidden)

            TableColumn("CRC", value: \.sortChecksum) { node in
                NumberCell(
                    text: node.checksumDescription.isEmpty ? "--" : node.checksumDescription,
                    monospaced: true)
            }
            .width(min: 70, ideal: 80)
            .customizationID("crc")
            .defaultVisibility(.hidden)

            TableColumn("Permissions", value: \.sortPermissions) { node in
                NumberCell(
                    text: node.permissionsDescription.isEmpty ? "--" : node.permissionsDescription,
                    monospaced: true)
            }
            .width(min: 80, ideal: 90)
            .customizationID("permissions")
            .defaultVisibility(.hidden)
        } rows: {
            if browser.isShowingMatches {
                ForEach(browser.matches) { TableRow($0) }
            } else {
                ForEach(browser.roots) { root in
                    if let children = root.outlineChildren {
                        DisclosureTableRow(
                            root,
                            isExpanded: Binding(
                                get: { expandedRoots.contains(root.id) },
                                set: { expanded in
                                    if expanded { expandedRoots.insert(root.id) } else { expandedRoots.remove(root.id) }
                                }
                            )
                        ) {
                            OutlineGroup(children, children: \.outlineChildren) { TableRow($0) }
                        }
                    } else {
                        TableRow(root)
                    }
                }
            }
        }
        .finderTableStyle(iconSize: clampedIconSize)
        .focused($tableFocused)
        .defaultFocus($tableFocused, true)
        .contextMenu(forSelectionType: ArchiveNode.ID.self) { ids in
            menu(for: ids)
        } primaryAction: { ids in
            open(ids)
        }
        .onKeyPress(.space) {
            if browser.previewURL != nil {
                browser.previewURL = nil
                return .handled
            }
            guard let node = browser.previewableSelection else { return .ignored }
            Task { await browser.preview(node) }
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "="), phases: .down) { press in
            guard press.modifiers == .command else { return .ignored }
            increaseIconSize()
            return .handled
        }
        .onDeleteCommand {
            guard browser.canEdit, !browser.selection.isEmpty else { return }
            let ids = browser.selection
            Task { await browser.delete(ids) }
        }
        // Item providers, as on the main window: that is the route that
        // brings a Finder drag's sandbox extension along with the URL.
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard browser.canEdit else { return false }
            let target = addTarget
            Task {
                let urls = await fileURLs(from: providers)
                await browser.add(urls, into: target)
            }
            return true
        }
        // Rows dragged out become files where they land: see DragOut.swift.
        .background(ArchiveDragSource(browser: browser))
        .overlay {
            if browser.isShowingMatches, browser.matches.isEmpty {
                ContentUnavailableView.search(text: browser.searchText)
            }
        }
        .overlay(alignment: .bottom) {
            if isDropTargeted {
                Label(
                    browser.canEdit
                        ? String(localized: "Add to \(addTargetName)")
                        : String(
                            localized:
                                "Cannot change this archive: \(browser.editBlockedReason ?? String(localized: "busy"))"),
                    systemImage: browser.canEdit ? "plus.circle.fill" : "nosign"
                )
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .floatingCapsule()
                .padding(.bottom, 16)
            }
        }
    }

    @ViewBuilder
    private func menu(for ids: Set<ArchiveNode.ID>) -> some View {
        let nodes = ids.compactMap { browser.current?.tree.node($0) }
        if nodes.count == 1, let node = nodes.first, !node.isDirectory {
            Button("Quick Look", systemImage: "eye") { Task { await browser.preview(node) } }
            Button("Open as Archive", systemImage: "shippingbox") { Task { await browser.descend(into: node) } }
            Divider()
        }
        if !nodes.isEmpty {
            Button("Extract…", systemImage: "arrow.down.document") {
                browser.selection = ids
                chooseDestinationAndExtract()
            }
            Button("Extract Here", systemImage: "arrow.down.to.line") {
                browser.selection = ids
                Task { await browser.extract(to: browser.defaultDestination) }
            }
        }
        if browser.editBlockedReason == nil {
            Divider()
            if nodes.count == 1, let node = nodes.first {
                Button("Rename…", systemImage: "pencil") { renaming = node }
                    .disabled(!browser.canEdit)
            }
            if !nodes.isEmpty {
                Button("Delete", systemImage: "trash") { Task { await browser.delete(ids) } }
                    .disabled(!browser.canEdit)
            }
            Button("Add Files…", systemImage: "plus") {
                browser.selection = ids
                chooseFilesToAdd()
            }
            .disabled(!browser.canEdit)
        }
        if nodes.count == 1, let node = nodes.first {
            Divider()
            Button("Copy Path", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(node.path, forType: .string)
            }
        }
    }

    /// Double-click: into a folder, into a nested archive, or a look at a
    /// file.
    private func open(_ ids: Set<ArchiveNode.ID>) {
        guard ids.count == 1, let id = ids.first, let node = browser.current?.tree.node(id)
        else { return }
        if node.isDirectory {
            // From search results too: the folder, not more matches.
            browser.searchText = ""
            browser.filter = .everything
            browser.enter(node)
            return
        }
        Task {
            if browser.looksLikeArchive(node) {
                await browser.descend(into: node)
            } else {
                await browser.preview(node)
            }
        }
    }
}

// MARK: - Toolbar

extension BrowserContent {
    @ToolbarContentBuilder
    private var toolbar: some CustomizableToolbarContent {
        ToolbarItem(id: "navigation", placement: .navigation) {
            ControlGroup {
                Button("Back", systemImage: "chevron.left") { browser.goBackInHistory() }
                    .disabled(!browser.canGoBackInHistory || browser.activity != nil)
                    .help("See the previous location")
                Button("Forward", systemImage: "chevron.right") { browser.goForwardInHistory() }
                    .disabled(!browser.canGoForwardInHistory || browser.activity != nil)
                    .help("See the next location")
            } label: {
                Label("Back/Forward", systemImage: "chevron.left.chevron.right")
            }
            .controlGroupStyle(.navigation)
        }
        ToolbarItem(id: "filter") {
            Menu {
                Picker("Show", selection: $browser.filter) {
                    ForEach(EntryFilter.allCases) { filter in
                        Label(filter.title, systemImage: filter.systemImage).tag(filter)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                if browser.filter == .everything {
                    Label("Filter", systemImage: EntryFilter.everything.systemImage)
                        .labelStyle(.iconOnly)
                } else {
                    Label(browser.filter.title, systemImage: browser.filter.systemImage)
                        .labelStyle(.titleAndIcon)
                }
            }
            .help("Show only one kind of file")
        }
        ToolbarItem(id: "extract", placement: .primaryAction) {
            Button("Extract…", systemImage: "arrow.down.document") {
                chooseDestinationAndExtract()
            }
            .help(browser.extractionSummary)
        }
        ToolbarItem(id: "more") {
            Menu {
                Button("Quick Look", systemImage: "eye") {
                    if let node = browser.previewableSelection { Task { await browser.preview(node) } }
                }
                .disabled(browser.previewableSelection == nil || browser.activity != nil)

                if browser.editBlockedReason == nil {
                    Divider()
                    Button("Add Files…", systemImage: "plus") { chooseFilesToAdd() }
                        .disabled(!browser.canEdit)
                    Button("Delete", systemImage: "trash") {
                        let ids = browser.selection
                        Task { await browser.delete(ids) }
                    }
                    .disabled(!browser.canEdit || browser.selection.isEmpty)
                }

                Divider()
                Button("Test", systemImage: "checkmark.shield") { Task { await browser.test() } }
                Button("Checksums", systemImage: "number") { Task { await browser.showChecksums() } }
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .disabled(browser.activity != nil)
            .help("More actions for this archive")
        }
        ToolbarItem(id: "inspector") {
            Button("Inspector", systemImage: "sidebar.trailing") {
                showInspector.toggle()
            }
            .help("Show or hide the Inspector")
        }
        optionalToolbarItems
    }

    @ToolbarContentBuilder
    private var optionalToolbarItems: some CustomizableToolbarContent {
        ToolbarItem(id: "quicklook", showsByDefault: false) {
            Button("Quick Look", systemImage: "eye") {
                if let node = browser.previewableSelection { Task { await browser.preview(node) } }
            }
            .disabled(browser.previewableSelection == nil || browser.activity != nil)
            .help("Preview the selected file")
        }
        ToolbarItem(id: "add", showsByDefault: false) {
            Button("Add Files…", systemImage: "plus") { chooseFilesToAdd() }
                .disabled(!browser.canEdit)
                .help(
                    browser.editBlockedReason.map { String(localized: "Cannot change this archive: \($0)") }
                        ?? String(localized: "Add files to \(addTargetName)"))
        }
        ToolbarItem(id: "delete", showsByDefault: false) {
            Button("Delete", systemImage: "trash") {
                let ids = browser.selection
                Task { await browser.delete(ids) }
            }
            .disabled(!browser.canEdit || browser.selection.isEmpty)
            .help("Remove the selected items from the archive")
        }
        ToolbarItem(id: "test", showsByDefault: false) {
            Button("Test", systemImage: "checkmark.shield") { Task { await browser.test() } }
                .disabled(browser.activity != nil)
                .help(
                    browser.selection.isEmpty
                        ? Text("Check every entry decodes intact")
                        : Text("Check the selected entries decode intact"))
        }
        ToolbarItem(id: "checksums", showsByDefault: false) {
            Button("Checksums", systemImage: "number") { Task { await browser.showChecksums() } }
                .disabled(browser.activity != nil)
                .help("Checksums of the selected entries, or all of them")
        }
    }
}

// MARK: - Actions

extension BrowserContent {
    private func autoExpandSingleRootIfNeeded() {
        guard let level = browser.current,
            browser.currentFolder == nil,
            browser.roots.count == 1,
            let only = browser.roots.first,
            only.isDirectory,
            autoExpandedLevelID != level.id
        else { return }
        expandedRoots.insert(only.id)
        autoExpandedLevelID = level.id
    }

    private var clampedIconSize: Double {
        Self.iconSizes.min { abs($0 - iconSize) < abs($1 - iconSize) } ?? 16
    }

    private func increaseIconSize() {
        let current = clampedIconSize
        if let next = Self.iconSizes.first(where: { $0 > current }) {
            iconSize = next
        }
    }

    private func decreaseIconSize() {
        let current = clampedIconSize
        if let previous = Self.iconSizes.last(where: { $0 < current }) {
            iconSize = previous
        }
    }

    private func resetIconSize() {
        iconSize = 16
    }

    private func makeActions() -> BrowserActions {
        let singleNode: ArchiveNode? =
            if browser.selection.count == 1,
                let id = browser.selection.first
            {
                browser.current?.tree.node(id)
            } else {
                nil
            }
        return BrowserActions(
            canGoBack: browser.canGoBackInHistory && browser.activity == nil,
            canGoForward: browser.canGoForwardInHistory && browser.activity == nil,
            canGoUp: browser.canGoUp && browser.activity == nil,
            canOpenSelection: singleNode != nil && browser.activity == nil,
            canQuickLook: browser.previewableSelection != nil && browser.activity == nil,
            canEdit: browser.canEdit,
            hasSelection: !browser.selection.isEmpty,
            hasSingleSelection: singleNode != nil,
            isBusy: browser.activity != nil,
            isInspectorShown: showInspector,
            isPathBarShown: showPathBar,
            isStatusBarShown: showStatusBar,
            canIncreaseIconSize: clampedIconSize < (Self.iconSizes.last ?? 32),
            canDecreaseIconSize: clampedIconSize > (Self.iconSizes.first ?? 16),
            canResetIconSize: clampedIconSize != 16,
            goBack: { browser.goBackInHistory() },
            goForward: { browser.goForwardInHistory() },
            goUp: { browser.goUp() },
            openSelection: { open(browser.selection) },
            quickLook: {
                if let node = browser.previewableSelection { Task { await browser.preview(node) } }
            },
            extract: { chooseDestinationAndExtract() },
            addFiles: { chooseFilesToAdd() },
            renameSelection: {
                if let node = singleNode { renaming = node }
            },
            deleteSelection: {
                let ids = browser.selection
                Task { await browser.delete(ids) }
            },
            copyPath: {
                guard let node = singleNode else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(node.path, forType: .string)
            },
            test: { Task { await browser.test() } },
            checksums: { Task { await browser.showChecksums() } },
            toggleInspector: { showInspector.toggle() },
            togglePathBar: { showPathBar.toggle() },
            toggleStatusBar: { showStatusBar.toggle() },
            increaseIconSize: { increaseIconSize() },
            decreaseIconSize: { decreaseIconSize() },
            resetIconSize: { resetIconSize() }
        )
    }

    private func chooseFilesToAdd() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Add to \(addTargetName) in “\(browser.current?.title ?? "")”:")
        panel.prompt = String(localized: "Add")
        let onlyOlder = NSButton(
            checkboxWithTitle: String(localized: "Only replace entries older than the file"),
            target: nil, action: nil)
        onlyOlder.state = browser.preferences.onlyReplaceOlder ? .on : .off
        panel.accessoryView = onlyOlder
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        browser.preferences.onlyReplaceOlder = onlyOlder.state == .on
        let target = addTarget
        Task { await browser.add(panel.urls, into: target) }
    }

    private func chooseDestinationAndExtract() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = browser.defaultDestination
        panel.message = String(localized: "Extract \(browser.extractionSummary.lowercasedFirst) into:")
        panel.prompt = String(localized: "Extract")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        FolderAccess.shared.grant(folder)
        Task { await browser.extract(to: folder) }
    }
}

extension String {
    fileprivate var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
