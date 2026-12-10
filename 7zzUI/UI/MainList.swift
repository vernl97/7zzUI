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

/// One row of the main window's table: something gathered, or a job. The
/// gathered ones carry their metadata so the sortable columns can read it.
private enum MainRow: Identifiable {
    case archive(URL, StagedFileMetadata)
    case item(URL, StagedFileMetadata)
    case job(Job)

    enum ID: Hashable {
        case archive(URL)
        case item(URL)
        case job(UUID)
    }

    var id: ID {
        switch self {
        case .archive(let url, _): .archive(url)
        case .item(let url, _): .item(url)
        case .job(let job): .job(job.id)
        }
    }

    // Keys for the column comparators.
    var sortName: String {
        switch self {
        case .archive(let url, _), .item(let url, _): url.lastPathComponent
        case .job(let job): job.title
        }
    }

    /// Real bytes, so 9 KB sorts before 10 MB. A folder has none to show,
    /// and -1 puts folders first when ascending, last when descending.
    var sortSize: Int64 {
        switch self {
        case .archive(_, let metadata), .item(_, let metadata): metadata.bytes ?? -1
        case .job(let job):
            job.outcome.map { Int64(clamping: job.isExtraction ? $0.bytes : $0.archiveSize) } ?? -1
        }
    }

    var sortKind: String {
        switch self {
        case .archive(_, let metadata), .item(_, let metadata): metadata.kind
        case .job(let job): job.statusLine
        }
    }
}

private struct StagedFileMetadata {
    /// Nil for a folder: the Finder shows no size until asked to work it out.
    let bytes: Int64?
    let kind: String
    let icon: NSImage

    var size: String { bytes.map { Display.bytes(UInt64($0)) } ?? "--" }

    init(url: URL) {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .localizedTypeDescriptionKey])
        if values?.isDirectory != true, let bytes = values?.fileSize {
            self.bytes = Int64(bytes)
        } else {
            bytes = nil
        }
        kind = values?.localizedTypeDescription ?? ""
        icon = NSWorkspace.shared.icon(forFile: url.path(percentEncoded: false))
    }
}

/// Metadata read once per gathered URL. A class so that `body` can fill it:
/// a @State dictionary can't be written during a render, and reading the
/// disk on every render made scrolling and sorting visibly slower.
private final class MetadataCache {
    private var entries: [URL: StagedFileMetadata] = [:]

    func metadata(for url: URL) -> StagedFileMetadata {
        if let known = entries[url] { return known }
        let made = StagedFileMetadata(url: url)
        entries[url] = made
        return made
    }

    func prune(keeping urls: Set<URL>) {
        entries = entries.filter { urls.contains($0.key) }
    }
}

/// What the Go and Edit menus can do to the main window's list.
struct MainListActions {
    let canOpen: Bool
    let canClear: Bool
    let open: () -> Void
    let clear: () -> Void
}

private struct MainListActionsKey: FocusedValueKey {
    typealias Value = MainListActions
}

extension FocusedValues {
    var mainListActions: MainListActions? {
        get { self[MainListActionsKey.self] }
        set { self[MainListActionsKey.self] = newValue }
    }
}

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

    var body: some View {
        Table(
            of: MainRow.self, selection: $selection,
            sortOrder: $sortOrder, columnCustomization: $columns
        ) {
            TableColumn("Name", value: \.sortName, comparator: .localizedStandard) { row in
                switch row {
                case .archive(let url, let metadata), .item(let url, let metadata):
                    FileNameCell(url: url, icon: metadata.icon)
                case .job(let job):
                    JobRow(job: job)
                }
            }
            .width(min: 200, ideal: 340)
            .customizationID("name")
            .disabledCustomizationBehavior(.visibility)

            TableColumn("Size", value: \.sortSize) { row in
                Text(size(of: row))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 80)
            .alignment(.trailing)
            .customizationID("size")

            TableColumn("Kind", value: \.sortKind, comparator: .localizedStandard) { row in
                Text(kind(of: row))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .width(min: 100, ideal: 200)
            .customizationID("kind")
        } rows: {
            if !model.stagedArchives.isEmpty {
                Section {
                    ForEach(stagedRows(model.stagedArchives, MainRow.archive)) { row in
                        TableRow(row).itemProvider { dragProvider(for: row) }
                    }
                } header: {
                    Text("To Extract")
                }
            }
            if !model.stagedItems.isEmpty {
                Section {
                    ForEach(stagedRows(model.stagedItems, MainRow.item)) { row in
                        TableRow(row).itemProvider { dragProvider(for: row) }
                    }
                } header: {
                    Text("To Compress")
                }
            }
            // Activity stays in the order things were started.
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
            menu(for: ids)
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
        .onChange(of: stagedURLs) { _, urls in
            metadataCache.prune(keeping: Set(urls))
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

    // MARK: Columns

    private func size(of row: MainRow) -> String {
        switch row {
        case .archive(_, let metadata), .item(_, let metadata):
            return metadata.size
        case .job(let job):
            // As the Finder does mid-copy: the Kind column has the progress.
            guard let outcome = job.outcome else { return "--" }
            return Display.bytes(job.isExtraction ? outcome.bytes : outcome.archiveSize)
        }
    }

    /// The Finder's Kind for a file; for a job, what it is doing or did.
    private func kind(of row: MainRow) -> String {
        switch row {
        case .archive(_, let metadata), .item(_, let metadata):
            return metadata.kind
        case .job(let job):
            return job.statusLine
        }
    }

    // MARK: Actions

    @ViewBuilder
    private func menu(for ids: Set<MainRow.ID>) -> some View {
        if ids.isEmpty {
            // Blank space in the list, as in the Finder's.
            Button("Add Files…") { model.chooseItemsToStage() }
        } else {
            let files = files(in: ids)
            let jobs = jobs(in: ids)
            let hasCancellable = jobs.contains { !$0.isFinished }

            if canOpen(ids) {
                Button("Open") { open(ids) }
            }
            if ids.count == 1, let job = jobs.first {
                jobMenu(job)
            }
            if let file = files.first {
                if files.count == 1 {
                    Button("Quick Look “\(file.lastPathComponent)”") { quickLook(file, of: ids) }
                } else {
                    Button("Quick Look \(files.count) Items") { quickLook(file, of: ids) }
                }
            }
            if !revealableURLs(in: ids).isEmpty {
                Button("Show in Finder") { reveal(ids) }
            }
            if !files.isEmpty || hasCancellable {
                Divider()
            }
            if ids.count == 1, let job = jobs.first, job.canPause {
                Button(job.isPaused ? "Resume" : "Pause") { job.togglePause() }
            }
            if hasCancellable {
                Button("Cancel") { jobs.forEach { $0.cancel() } }
            }
            if !files.isEmpty {
                // Only the gathered files: a job isn't removed, it is stopped.
                Button("Remove from List") { remove(Set(ids.filter { !$0.isJob })) }
            }
        }
    }

    /// What a single job offers beyond the common items. Opening it shows
    /// what it made, so browsing the archive it worked on is its own item.
    @ViewBuilder
    private func jobMenu(_ job: Job) -> some View {
        if let report = job.testReport {
            Button("Show Report") { model.shownTestReport = report }
        }
        if let archive = job.browsableArchive {
            Button("Show Contents") { model.browse([archive]) }
            if !job.isTest {
                Button("Test") { model.test([archive]) }
            }
        }
    }

    /// Double-click or ⌘↓ (Go › Open). Return stays with the default button
    /// in the bar. Archives open in a browser and anything else is shown in
    /// the Finder; a finished job shows what it made.
    private func open(_ ids: Set<MainRow.ID>) {
        let files = files(in: ids)
        let archives = files.filter(ArchiveNaming.looksLikeArchive)
        let others = files.filter { !ArchiveNaming.looksLikeArchive($0) }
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
        model.stagedArchives.filter { ids.contains(.archive($0)) }
            + model.stagedItems.filter { ids.contains(.item($0)) }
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

extension MainRow.ID {
    fileprivate var isJob: Bool {
        if case .job = self { true } else { false }
    }
}

/// The bottom bar: finished jobs on the left, starting on the right, one
/// default button — where a Mac window keeps the button that commits.
/// The list scrolls under it: see `edgeBar`.
private struct ActionBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let hasArchives = !model.stagedArchives.isEmpty
        let hasItems = !model.stagedItems.isEmpty

        HStack(spacing: 8) {
            if model.queue.hasFinishedJobs {
                Button("Clear Finished") { model.queue.clearFinished() }
            }
            Spacer(minLength: 8)
            if hasArchives {
                Button("Start Extraction") { model.extractStaged() }
                    // Return starts whichever is alone; with both
                    // gathered, it is the archive, which asks first.
                    .keyboardShortcut(hasItems ? nil : .defaultAction)
            }
            if hasItems {
                Button("Create Archive…") { model.compressStaged() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

private struct FileNameCell: View {
    let url: URL
    let icon: NSImage

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 16, height: 16)
            Text(url.lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .help(url.path(percentEncoded: false))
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
