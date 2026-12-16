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
import SwiftUI

/// What is gathered and what is running, as sections of one Finder-style
/// list: Name, Size and Kind, small icons. Only a running job has a button
/// on its row, a stop control like the Finder's on a file being copied.
/// Space previews, a double-click or ⌘↓ opens, Delete removes — as in the
/// Finder.
struct MainList: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Set<MainRow.ID> = []
    @State private var sortOrder: [KeyPathComparator<MainRow>] = []
    @SceneStorage("MainColumns.v1") private var columns = TableColumnCustomization<MainRow>()
    @State private var previewURL: URL?
    @State private var metadataCache = MetadataCache()
    /// Memoized gathered rows, rebuilt only on staged/sort changes below —
    /// never in `body`, where 15 Hz job ticks re-sorted thousands of rows.
    @State private var stagedArchiveRows: [MainRow] = []
    @State private var stagedItemRows: [MainRow] = []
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

    private func job(_ id: UUID) -> Job? {
        model.queue.jobs.first { $0.id == id }
    }

    // MARK: Actions

    /// Double-click or ⌘↓ (Go › Open). Return stays with the default button
    /// in the bar. Archives open in a browser and anything else is shown in
    /// the Finder; a finished job shows what it made.
    private func open(_ ids: Set<MainRow.ID>) {
        let archives = stagedArchiveRows.compactMap { ids.contains($0.id) ? $0.fileURL : nil }
        let others = stagedItemRows.compactMap { ids.contains($0.id) ? $0.fileURL : nil }
        if !archives.isEmpty { model.browse(archives) }
        if !others.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(others) }

        for job in jobs(in: ids) {
            if let report = job.testReport {
                model.shownTestReport = report
            } else if job.resultURL != nil {
                job.revealResult()
            } else if let archive = job.browsableArchive {
                model.browse([archive])
            }
        }
    }

    /// Whether `open` would do anything: a running job has nothing yet.
    private func canOpen(_ ids: Set<MainRow.ID>) -> Bool {
        !files(in: ids).isEmpty
            || jobs(in: ids).contains { $0.testReport != nil || $0.resultURL != nil || $0.browsableArchive != nil }
    }

    /// The files themselves and what finished jobs made.
    private func revealableURLs(in ids: Set<MainRow.ID>) -> [URL] {
        files(in: ids) + jobs(in: ids).compactMap(\.resultURL)
    }

    private func reveal(_ ids: Set<MainRow.ID>) {
        let jobs = jobs(in: ids)
        // A job knows best where its own result goes: see `revealResult`.
        if files(in: ids).isEmpty, jobs.count == 1, let job = jobs.first {
            job.revealResult()
        } else {
            NSWorkspace.shared.activateFileViewerSelecting(revealableURLs(in: ids))
        }
    }

    /// Delete: gathered items leave the list; jobs still to finish stop.
    private func remove(_ ids: Set<MainRow.ID>) {
        for id in ids {
            switch id {
            case .archive(let url): model.unstageArchive(url)
            case .item(let url): model.unstage(url)
            case .job(let id): job(id)?.cancel()
            }
        }
        selection.subtract(ids.filter { !$0.isJob })
    }

    /// The files and folders among `ids`, in list order.
    private func files(in ids: Set<MainRow.ID>) -> [URL] {
        (stagedArchiveRows + stagedItemRows).compactMap { row in
            guard ids.contains(row.id) else { return nil }
            return row.fileURL
        }
    }

    /// The preview can only page through the selection, so a right-clicked
    /// row outside it becomes the selection first.
    private func quickLook(_ file: URL, of ids: Set<MainRow.ID>) {
        if selection != ids { selection = ids }
        previewURL = file
    }

    private func jobs(in ids: Set<MainRow.ID>) -> [Job] {
        model.queue.jobs.filter { ids.contains(.job($0.id)) }
    }
}

#if DEBUG
    #Preview {
        let prefs = Preferences(defaults: UserDefaults(suiteName: "Preview-\(UUID().uuidString)")!)
        prefs.hasShownWelcome = true
        let model = AppModel(preferences: prefs)
        return ContentView()
            .environment(model)
            .frame(width: 720, height: 520)
    }

    #Preview("Gathered") {
        let prefs = Preferences(defaults: UserDefaults(suiteName: "Preview-\(UUID().uuidString)")!)
        prefs.hasShownWelcome = true
        let model = AppModel(preferences: prefs)
        model.stageArchives([URL(filePath: "/tmp/Photos 2026.zip"), URL(filePath: "/tmp/Backup.7z")])
        model.stage([URL(filePath: "/System/Library/CoreServices/Finder.app"), URL(filePath: "/etc/hosts")])
        let running = Job(.extract(archive: URL(filePath: "/tmp/ProjectBackup.7z")))
        running.begin()
        running.totalBytes = 120_000_000
        running.completedBytes = 48_000_000
        let done = Job(.extract(archive: URL(filePath: "/tmp/Assets.zip")))
        done.begin()
        done.finish(ArchiveOutcome(files: 42, folders: 5, bytes: 18_400_000), at: URL(filePath: "/tmp/Assets"))
        model.queue.seedForPreview([done, running])
        return ContentView()
            .environment(model)
            .frame(width: 720, height: 520)
    }
#endif
