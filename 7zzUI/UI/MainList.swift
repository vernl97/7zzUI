//
//  MainList.swift
//  7zzUI
//
//  The main window once something is gathered: archives to extract,
//  items to compress and the queue in one Finder-style list, with the
//  buttons that start them in a bar along the bottom.
//

import AppKit
import QuickLook
import SevenZipCore
import SwiftUI

/// What is gathered and what is running, as sections of one Finder-style
/// list: Name, Size and Kind, small icons. Only a running job has a button
/// on its row, a stop control like the Finder's on a file being copied.
/// Space previews, a double-click or ⌘↓ opens, Delete removes — as in the
/// Finder.
struct MainList: View {
    @Environment(AppModel.self) var model
    @State var selection: Set<MainRow.ID> = []
    @State private var sortOrder: [KeyPathComparator<MainRow>] = []
    @SceneStorage("MainColumns.v1") private var columns = TableColumnCustomization<MainRow>()
    @State var previewURL: URL?
    @State private var metadataCache = MetadataCache()
    /// Memoized gathered rows, rebuilt only on staged/sort changes below —
    /// never in `body`, where 15 Hz job ticks re-sorted thousands of rows.
    @State var stagedArchiveRows: [MainRow] = []
    @State var stagedItemRows: [MainRow] = []
    @State private var stagedRowsGeneration = 0

    var body: some View {
        Table(
            of: MainRow.self, selection: $selection,
            sortOrder: $sortOrder, columnCustomization: $columns
        ) {
            TableColumn("Name", value: \.sortName, comparator: .localizedStandard) { row in
                MainListNameCell(row: row)
            }
            .width(min: 200, ideal: 340)
            .customizationID("name")
            .disabledCustomizationBehavior(.visibility)

            TableColumn("Size", value: \.sortSize) { row in
                MainListSizeCell(row: row)
            }
            .width(min: 60, ideal: 80)
            .alignment(.trailing)
            .customizationID("size")

            TableColumn("Kind", value: \.sortKind, comparator: .localizedStandard) { row in
                MainListKindCell(row: row)
            }
            .width(min: 100, ideal: 200)
            .customizationID("kind")
        } rows: {
            if !stagedArchiveRows.isEmpty {
                Section {
                    ForEach(stagedArchiveRows) { row in
                        TableRow(row).itemProvider { dragProvider(for: row) }
                    }
                } header: {
                    Text("To Extract")
                }
            }
            if !stagedItemRows.isEmpty {
                Section {
                    ForEach(stagedItemRows) { row in
                        TableRow(row).itemProvider { dragProvider(for: row) }
                    }
                } header: {
                    Text("To Compress")
                }
            }
            // Activity stays in start order; staged rows are memoized in @State.
            if !model.queue.jobs.isEmpty {
                Section {
                    ForEach(model.queue.jobs) { job in
                        TableRow(MainRow.job(job)).itemProvider { dragProvider(for: .job(job)) }
                    }
                } header: {
                    Text("Activity")
                }
            }
        }
        .finderTableStyle()
        .accessibilityIdentifier(AccessibilityID.Main.jobList)
        .contextMenu(forSelectionType: MainRow.ID.self) { ids in
            let selectedFiles = files(in: ids)
            let selectedJobs = jobs(in: ids)
            MainListMenu(
                model: model,
                ids: ids,
                files: selectedFiles,
                jobs: selectedJobs,
                canOpen: canOpen(files: selectedFiles, jobs: selectedJobs),
                canReveal: !selectedFiles.isEmpty || selectedJobs.contains { $0.resultURL != nil },
                onOpen: { open(ids) },
                onQuickLook: { file in quickLook(file, of: ids) },
                onReveal: { reveal(ids) },
                onRemove: { remove($0) }
            )
        } primaryAction: { ids in
            open(ids)
        }
        .onKeyPress(.space) {
            if previewURL != nil {
                previewURL = nil
                return .handled
            }
            guard let url = files(in: selection).first else { return .ignored }
            previewURL = url
            return .handled
        }
        .onDeleteCommand { remove(selection) }
        .modifier(
            MainListSelectionModifier(
                model: model, selection: $selection, previewURL: $previewURL,
                archives: stagedArchiveRows, items: stagedItemRows,
                onOpen: { open($0) })
        )
        .onChange(of: model.stagedArchives, initial: true) { stagedDidChange() }
        .onChange(of: model.stagedItems) { stagedDidChange() }
        .onChange(of: sortOrder) { _, _ in
            rebuildStagedRows()
        }
        .onChange(of: model.queue.jobs.map(\.id)) { _, _ in
            pruneSelection()
        }
        .edgeBar(.bottom) {
            ActionBar()
        }
    }

    private func stagedDidChange() {
        prewarmStagedMetadata()
        pruneSelection()
    }

    /// The gathered URLs as rows, in the order the headers ask for.
    private func stagedRows(_ urls: [URL], _ make: (URL, StagedFileMetadata) -> MainRow) -> [MainRow] {
        urls.map { make($0, metadataCache.metadata(for: $0)) }.sorted(using: sortOrder)
    }

    /// Refreshes the memoized rows from the cache; never called from `body`.
    private func rebuildStagedRows() {
        stagedArchiveRows = stagedRows(model.stagedArchives, MainRow.archive)
        stagedItemRows = stagedRows(model.stagedItems, MainRow.item)
    }

    /// Prunes the cache, prewarms misses off-main, then rebuilds the rows.
    private func prewarmStagedMetadata() {
        let urls = model.stagedArchives + model.stagedItems
        metadataCache.prune(keeping: Set(urls))
        stagedRowsGeneration += 1
        let generation = stagedRowsGeneration
        guard !urls.isEmpty, !metadataCache.containsAll(urls) else {
            rebuildStagedRows()
            return
        }
        let cache = metadataCache
        Task {
            await Task.detached { cache.prewarm(urls) }.value
            guard stagedRowsGeneration == generation else { return }
            rebuildStagedRows()
        }
    }

    /// Dragged to another app, a gathered row is the file itself and a
    /// finished job is what it made.
    private func dragProvider(for row: MainRow) -> NSItemProvider? {
        let url: URL?
        switch row {
        case .archive(let url0, _), .item(let url0, _): url = url0
        case .job(let job): url = job.resultURL
        }
        return url.flatMap { NSItemProvider(contentsOf: $0) }
    }

    /// Keeps the selection to rows that still exist. Called from the staged
    /// and job observers, so selection changes never rebuild the valid set.
    private func pruneSelection() {
        guard !selection.isEmpty else { return }
        let valid = Self.validIDs(
            archives: model.stagedArchives, items: model.stagedItems, jobs: model.queue.jobs)
        let remaining = selection.intersection(valid)
        if remaining != selection { selection = remaining }
    }
}
