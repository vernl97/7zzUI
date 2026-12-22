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
            MainListMenu(
                model: model,
                ids: ids,
                files: files(in: ids),
                jobs: jobs(in: ids),
                canOpen: canOpen(ids),
                canReveal: !revealableURLs(in: ids).isEmpty,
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
            guard let url = selectedFiles.first else { return .ignored }
            previewURL = url
            return .handled
        }
        .quickLookPreview($previewURL, in: selectedFiles)
        .onDeleteCommand { remove(selection) }
        .focusedSceneValue(
            \.mainListActions,
            MainListActions(
                canOpen: canOpen(selection),
                canClear: !stagedURLs.isEmpty,
                open: { open(selection) },
                clear: {
                    model.clearStagedArchives()
                    model.clearStaged()
                }
            )
        )
        .onChange(of: model.stagedArchives, initial: true) { _, _ in
            prewarmStagedMetadata()
        }
        .onChange(of: model.stagedItems, initial: true) { _, _ in
            prewarmStagedMetadata()
        }
        .onChange(of: sortOrder) { _, _ in
            rebuildStagedRows()
        }
        .onChange(of: validIDs) { _, ids in
            selection.formIntersection(ids)
        }
        .edgeBar(.bottom) {
            ActionBar()
        }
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
        let urls = stagedURLs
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

    private var stagedURLs: [URL] {
        model.stagedArchives + model.stagedItems
    }

    private var validIDs: Set<MainRow.ID> {
        Set(
            model.stagedArchives.map { .archive($0) }
                + model.stagedItems.map { .item($0) }
                + model.queue.jobs.map { .job($0.id) })
    }

    /// Selected files and folders, in list order, for Quick Look.
    private var selectedFiles: [URL] {
        files(in: selection)
    }

    func job(_ id: UUID) -> Job? {
        model.queue.jobs.first { $0.id == id }
    }

}
