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

    var body: some View {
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
            guard let node = browser.previewableSelection else { return .ignored }
            Task { await browser.preview(node) }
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
        // brings a Finder drag's sandbox extension along with the URL.
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard browser.canEdit else { return false }
            let target = addTarget()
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
                BrowserEmptySearch(searchText: browser.searchText)
            }
        }
        .overlay(alignment: .bottom) {
            if isDropTargeted {
                BrowserDropHint(
                    canEdit: browser.canEdit,
                    addTargetName: addTargetName(),
                    editBlockedReason: browser.editBlockedReason)
            }
        }
    }
}
