//
//  BrowserContent.swift
//  7zzUI
//
//  The browser window's content over the opened archive: it owns the
//  window's state and wires it to the table, bars and toolbar it is
//  built from.
//

import AppKit
import QuickLook
import SwiftUI

struct BrowserContent: View {
    @Environment(\.undoManager) private var undoManager
    @Bindable var browser: ArchiveBrowser
    @SceneStorage("BrowserColumns.v3") private var columns = TableColumnCustomization<ArchiveNode>()
    private static let iconSizes: [Double] = [16, 24, 32]

    @SceneStorage("BrowserShowInspector") private var showInspector = false
    @SceneStorage("BrowserShowPathBar") private var showPathBar = false
    @SceneStorage("BrowserShowStatusBar") private var showStatusBar = true
    @SceneStorage("BrowserIconSize") private var iconSize: Double = 16
    @State private var expandedRoots: Set<ArchiveNode.ID> = []
    @State private var autoExpandedLevelID: ArchiveBrowser.Level.ID?
    @State private var renaming: ArchiveNode?
    /// The row renamed in place; a folder with contents renames in the sheet.
    @State private var inlineRenamingID: ArchiveNode.ID?
    /// The level the inline rename was started on, so a just-created folder's
    /// rename survives the reload's new level id.
    @State private var inlineRenamingLevelID: ArchiveBrowser.Level.ID?
    /// The folder a drag is over, so its row can show where the drop lands.
    // periphery:ignore - reached only through the $binding BrowserTable reads and writes
    @State private var hoveredDropTarget: ArchiveNode?

    var body: some View {
        // The path and the status line are bars the table scrolls under,
        // not panes stacked beside it: see `edgeBar`.
        BrowserTable(
            browser: browser,
            columns: $columns,
            expandedRoots: $expandedRoots,
            renaming: $renaming,
            clampedIconSize: clampedIconSize,
            addTargetName: { addTargetName },
            onIncreaseIconSize: { increaseIconSize() },
            onOpen: { ids in open(ids) },
            onExtract: { chooseDestinationAndExtract() },
            onAddFiles: { chooseFilesToAdd(to: addTarget, named: addTargetName) },
            inlineRenamingID: $inlineRenamingID,
            inlineRenamingLevelID: $inlineRenamingLevelID,
            hoveredDropTarget: $hoveredDropTarget
        )
        .edgeBar(.bottom, isPresent: showPathBar || showStatusBar) {
            BrowserBars(browser: browser, showPathBar: showPathBar, showStatusBar: showStatusBar)
        }
        .inspector(isPresented: $showInspector) {
            BrowserInspectorView(browser: browser, onExtract: { chooseDestinationAndExtract() })
                .inspectorColumnWidth(min: 220, ideal: 260, max: 360)
        }
        .searchable(text: $browser.searchText, placement: .toolbar, prompt: "Search")
        .quickLookPreview($browser.previewURL, in: browser.previewURLs)
        .toolbar(id: "archive-browser") {
            BrowserToolbar(
                browser: browser,
                showInspector: $showInspector,
                addTargetName: addTargetName,
                onExtract: { chooseDestinationAndExtract() },
                onAddFiles: { chooseFilesToAdd(to: addTarget, named: addTargetName) })
        }
        .sheet(item: $renaming) { node in
            RenameSheet(browser: browser, node: node)
        }
        .sheet(item: $browser.shownTestReport) { report in
            TestReportView(report: report) { browser.shownTestReport = nil }
        }
        .sheet(item: $browser.checksums) { checksums in
            ChecksumView(model: checksums) { browser.checksums = nil }
                .frame(width: 820, height: 440)
        }
        .modifier(
            BrowserActionsModifier(
                browser: browser,
                showInspector: $showInspector,
                showPathBar: $showPathBar,
                showStatusBar: $showStatusBar,
                canIncreaseIconSize: clampedIconSize < (Self.iconSizes.last ?? 32),
                canDecreaseIconSize: clampedIconSize > (Self.iconSizes.first ?? 16),
                canResetIconSize: clampedIconSize != 16,
                onOpenSelection: { open(browser.selection) },
                onAddFiles: { chooseFilesToAdd(to: addTarget, named: addTargetName) },
                onNewFolder: {
                    Task {
                        if let node = await browser.createFolder(in: addTarget) {
                            inlineRenamingLevelID = browser.current?.id
                            inlineRenamingID = node.id
                        }
                    }
                },
                onRename: { node in
                    // A folder with contents renames in the sheet, which can
                    // say that everything inside moves with it.
                    if node.isDirectory, node.fileCount > 0 {
                        renaming = node
                    } else {
                        inlineRenamingLevelID = browser.current?.id
                        inlineRenamingID = node.id
                    }
                },
                onIncreaseIconSize: { increaseIconSize() },
                onDecreaseIconSize: { decreaseIconSize() },
                onResetIconSize: { resetIconSize() })
        )
        .onAppear {
            browser.undoManager = undoManager
            autoExpandSingleRootIfNeeded()
        }
        .onChange(of: undoManager) { browser.undoManager = undoManager }
        .onChange(of: browser.current?.id) { _, newID in
            // Node ids are sequential per tree, so a new level (nested
            // archive, reload after an edit) reuses them for other folders.
            expandedRoots = []
            renaming = nil
            hoveredDropTarget = nil
            if inlineRenamingID == nil || inlineRenamingLevelID != newID {
                clearInlineRenaming()
            }
            autoExpandSingleRootIfNeeded()
        }
        .onChange(of: browser.current?.folderPath) { _, _ in
            clearTransientEditing()
        }
        .onChange(of: browser.previewURL) { _, url in
            // Closing Quick Look forgets the files it was paging through, so
            // the next look does not inherit a stale list.
            if url == nil { browser.previewURLs = [] }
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

    // MARK: - Actions

    /// A level or folder change can reuse node ids for other entries, so an
    /// in-flight rename or drop target must not carry over.
    private func clearTransientEditing() {
        clearInlineRenaming()
        renaming = nil
        hoveredDropTarget = nil
    }

    private func clearInlineRenaming() {
        inlineRenamingID = nil
        inlineRenamingLevelID = nil
    }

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
}

/// The menu actions as a scene value, in their own lightweight modifier.
/// Building them reads the selection, activity and history on every
/// arrow-key step; doing that in `BrowserContent.body` re-diffed the whole
/// window — the table and its columns included — each time. Here only this
/// modifier's body re-runs, and the content it wraps is passed through.
private struct BrowserActionsModifier: ViewModifier {
    let browser: ArchiveBrowser
    @Binding var showInspector: Bool
    @Binding var showPathBar: Bool
    @Binding var showStatusBar: Bool
    let canIncreaseIconSize: Bool
    let canDecreaseIconSize: Bool
    let canResetIconSize: Bool
    let onOpenSelection: () -> Void
    let onAddFiles: () -> Void
    let onNewFolder: () -> Void
    let onRename: (ArchiveNode) -> Void
    let onIncreaseIconSize: () -> Void
    let onDecreaseIconSize: () -> Void
    let onResetIconSize: () -> Void

    func body(content: Content) -> some View {
        content.focusedSceneValue(\.browserActions, makeActions())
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
            canCopy: !browser.selection.isEmpty && browser.activity == nil,
            canEdit: browser.canEdit,
            hasSelection: !browser.selection.isEmpty,
            hasSingleSelection: singleNode != nil,
            isInspectorShown: showInspector,
            isPathBarShown: showPathBar,
            isStatusBarShown: showStatusBar,
            canIncreaseIconSize: canIncreaseIconSize,
            canDecreaseIconSize: canDecreaseIconSize,
            canResetIconSize: canResetIconSize,
            goBack: { browser.goBackInHistory() },
            goForward: { browser.goForwardInHistory() },
            goUp: { browser.goUp() },
            openSelection: { onOpenSelection() },
            copySelection: { BrowserPasteboard.copy(browser.selection, from: browser) },
            addFiles: { onAddFiles() },
            newFolder: { onNewFolder() },
            renameSelection: {
                if let singleNode { onRename(singleNode) }
            },
            deleteSelection: {
                let ids = browser.selection
                Task { await browser.delete(ids) }
            },
            copyPath: {
                guard let singleNode else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(singleNode.path, forType: .string)
            },
            toggleInspector: { showInspector.toggle() },
            togglePathBar: { showPathBar.toggle() },
            toggleStatusBar: { showStatusBar.toggle() },
            increaseIconSize: { onIncreaseIconSize() },
            decreaseIconSize: { onDecreaseIconSize() },
            resetIconSize: { onResetIconSize() }
        )
    }
}
