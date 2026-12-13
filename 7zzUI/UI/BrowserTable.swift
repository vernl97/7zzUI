//
//  BrowserTable.swift
//  7zzUI
//
//  The archive browser's table: every entry in columns, with the Finder
//  list view's keyboard shortcuts, drag-in, drag-out and context menu.
//

import SwiftUI
import UniformTypeIdentifiers

struct BrowserTable: View {
    @Bindable var browser: ArchiveBrowser
    @Binding var columns: TableColumnCustomization<ArchiveNode>
    @Binding var expandedRoots: Set<ArchiveNode.ID>
    @Binding var renaming: ArchiveNode?
    /// The row being renamed in place. The sheet (`renaming`) stays for
    /// folders with contents, where the scope of the rename is worth saying.
    @Binding var inlineRenamingID: ArchiveNode.ID?
    /// The folder a drag is over, so its row can show where the drop lands.
    @Binding var hoveredDropTarget: ArchiveNode?
    let clampedIconSize: Double
    let addTarget: () -> ArchiveNode?
    /// A closure, not the string: the name depends on the selection, and
    /// computing it here would tie every selection change to a re-diff of
    /// the table and its columns. Only the drop hint reads it.
    let addTargetName: () -> String
    let onIncreaseIconSize: () -> Void
    let onOpen: (Set<ArchiveNode.ID>) -> Void
    let onExtract: () -> Void
    let onAddFiles: () -> Void

    @State private var isDropTargeted = false
    @FocusState private var tableFocused: Bool

    init(
        browser: ArchiveBrowser,
        columns: Binding<TableColumnCustomization<ArchiveNode>>,
        expandedRoots: Binding<Set<ArchiveNode.ID>>,
        renaming: Binding<ArchiveNode?>,
        clampedIconSize: Double,
        addTarget: @escaping () -> ArchiveNode?,
        addTargetName: @escaping () -> String,
        onIncreaseIconSize: @escaping () -> Void,
        onOpen: @escaping (Set<ArchiveNode.ID>) -> Void,
        onExtract: @escaping () -> Void,
        onAddFiles: @escaping () -> Void,
        inlineRenamingID: Binding<ArchiveNode.ID?> = .constant(nil),
        hoveredDropTarget: Binding<ArchiveNode?> = .constant(nil)
    ) {
        _browser = Bindable(wrappedValue: browser)
        _columns = columns
        _expandedRoots = expandedRoots
        _renaming = renaming
        _inlineRenamingID = inlineRenamingID
        _hoveredDropTarget = hoveredDropTarget
        self.clampedIconSize = clampedIconSize
        self.addTarget = addTarget
        self.addTargetName = addTargetName
        self.onIncreaseIconSize = onIncreaseIconSize
        self.onOpen = onOpen
        self.onExtract = onExtract
        self.onAddFiles = onAddFiles
    }

    var body: some View {
        Table(
            of: ArchiveNode.self, selection: $browser.selection,
            sortOrder: $browser.sortOrder, columnCustomization: $columns
        ) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { node in
                NameCell(
                    node: node, showsPath: browser.isShowingMatches, iconSize: clampedIconSize,
                    isRenaming: inlineRenamingID == node.id,
                    isDropHighlighted: hoveredDropTarget?.id == node.id,
                    browser: browser,
                    onFinishRename: { inlineRenamingID = nil })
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
            BrowserMenu(
                browser: browser, ids: ids, renaming: $renaming,
                onExtract: onExtract, onAddFiles: onAddFiles)
        } primaryAction: { ids in
            onOpen(ids)
        }
        .onKeyPress(.space) {
            if browser.previewURL != nil {
                browser.previewURL = nil
                return .handled
            }
            guard !browser.previewableNodes.isEmpty else { return .ignored }
            Task { await browser.previewSelection() }
            return .handled
        }
        .onKeyPress(.return) {
            // While a row is being renamed in place, Return belongs to its field.
            guard inlineRenamingID == nil, browser.canEdit, browser.selection.count == 1,
                let id = browser.selection.first,
                let node = browser.current?.tree.node(id)
            else { return .ignored }
            // A folder with contents renames in the sheet, which can say that
            // everything inside moves with it; everything else renames in place.
            if node.isDirectory, node.fileCount > 0 {
                renaming = node
            } else {
                inlineRenamingID = node.id
            }
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "="), phases: .down) { press in
            guard press.modifiers == .command else { return .ignored }
            onIncreaseIconSize()
            return .handled
        }
        .onDeleteCommand {
            guard browser.canEdit, !browser.selection.isEmpty else { return }
            let ids = browser.selection
            Task { await browser.delete(ids) }
        }
        // Item providers, as on the main window: that is the route that
        // brings a Finder drag's sandbox extension along with the URL. The
        // delegate finds the row under the pointer, so a drop can land in a
        // folder other than the selected one.
        .onDrop(
            of: [.fileURL],
            delegate: BrowserDropDelegate(
                browser: browser, isTargeted: $isDropTargeted,
                hoveredTarget: $hoveredDropTarget)
        )
        // Rows dragged out become files where they land: see DragOut.swift.
        .background(ArchiveDragSource(browser: browser))
        .overlay {
            if browser.isShowingMatches, browser.matches.isEmpty {
                if browser.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    BrowserEmptyFilter(browser: browser)
                } else {
                    BrowserEmptySearch(searchText: browser.searchText)
                }
            } else if browser.current != nil, browser.roots.isEmpty {
                BrowserEmptyArchive(isFolder: browser.currentFolder != nil)
            }
        }
        .overlay(alignment: .bottom) {
            if isDropTargeted {
                BrowserDropHint(
                    canEdit: browser.canEdit,
                    addTargetName: dropTargetName,
                    editBlockedReason: browser.editBlockedReason)
            }
        }
    }

    /// Where a drop would land, named the way the hint says it: the row
    /// under the pointer when there is one, otherwise whatever Add Files…
    /// would use.
    private var dropTargetName: String {
        guard let folder = hoveredDropTarget else { return addTargetName() }
        return folder.path.isEmpty
            ? String(localized: "the top of the archive")
            : "“\(folder.name)”"
    }
}
