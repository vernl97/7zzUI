import Foundation
import SwiftUI

extension MainList {
    // MARK: Actions

    /// Double-click or ⌘↓ (Go › Open). Return stays with the default button
    /// in the bar. Archives open in a browser and anything else is shown in
    /// the Finder; a finished job shows what it made.
    func open(_ ids: Set<MainRow.ID>) {
        let archives = stagedArchiveRows.compactMap { ids.contains($0.id) ? $0.fileURL : nil }
        let others = stagedItemRows.compactMap { ids.contains($0.id) ? $0.fileURL : nil }
        if !archives.isEmpty { model.browse(archives) }
        if !others.isEmpty { SystemWorkspaceClient.shared.activateFileViewerSelecting(others) }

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
    func canOpen(_ ids: Set<MainRow.ID>, fileURLs: [URL]? = nil, jobs knownJobs: [Job]? = nil) -> Bool {
        let selectedFiles = fileURLs ?? files(in: ids)
        if !selectedFiles.isEmpty { return true }
        let selectedJobs = knownJobs ?? jobs(in: ids)
        return selectedJobs.contains { $0.testReport != nil || $0.resultURL != nil || $0.browsableArchive != nil }
    }

    /// The files themselves and what finished jobs made.
    func revealableURLs(in ids: Set<MainRow.ID>) -> [URL] {
        files(in: ids) + jobs(in: ids).compactMap(\.resultURL)
    }

    func reveal(_ ids: Set<MainRow.ID>) {
        let jobs = jobs(in: ids)
        // A job knows best where its own result goes: see `revealResult`.
        if files(in: ids).isEmpty, jobs.count == 1, let job = jobs.first {
            job.revealResult()
        } else {
            SystemWorkspaceClient.shared.activateFileViewerSelecting(revealableURLs(in: ids))
        }
    }

    /// Delete: gathered items leave the list; jobs still to finish stop, and
    /// finished ones leave it too.
    func remove(_ ids: Set<MainRow.ID>) {
        for id in ids {
            switch id {
            case .archive(let url): model.unstageArchive(url)
            case .item(let url): model.unstage(url)
            case .job(let id): if let job = job(id) { model.queue.remove(job) }
            }
        }
        selection.subtract(ids.filter { !$0.isJob })
    }

    /// The files and folders among `ids`, in list order.
    func files(in ids: Set<MainRow.ID>) -> [URL] {
        Self.files(in: ids, archives: stagedArchiveRows, items: stagedItemRows)
    }

    /// The selected gathered rows, walked in place rather than copying both
    /// row arrays together first.
    static func files(
        in ids: Set<MainRow.ID>, archives: [MainRow], items: [MainRow]
    ) -> [URL] {
        guard !ids.isEmpty else { return [] }
        var urls: [URL] = []
        urls.reserveCapacity(min(ids.count, archives.count + items.count))
        for row in archives where ids.contains(row.id) {
            if let url = row.fileURL { urls.append(url) }
        }
        for row in items where ids.contains(row.id) {
            if let url = row.fileURL { urls.append(url) }
        }
        return urls
    }

    /// The IDs of every row the list currently shows.
    static func validIDs(archives: [URL], items: [URL], jobs: [Job]) -> Set<MainRow.ID> {
        var ids: Set<MainRow.ID> = []
        ids.reserveCapacity(archives.count + items.count + jobs.count)
        for url in archives { ids.insert(.archive(url)) }
        for url in items { ids.insert(.item(url)) }
        for job in jobs { ids.insert(.job(job.id)) }
        return ids
    }

    /// The preview can only page through the selection, so a right-clicked
    /// row outside it becomes the selection first.
    func quickLook(_ file: URL, of ids: Set<MainRow.ID>) {
        if selection != ids { selection = ids }
        previewURL = file
    }

    func jobs(in ids: Set<MainRow.ID>) -> [Job] {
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
