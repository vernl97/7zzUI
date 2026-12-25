//
//  AppModel+TakingWorkIn.swift
//  7zzUI
//
//  Taking dropped, opened and Finder-sent items in, and starting the work they mean.
//

import AppKit
import Foundation
import Observation
import SevenZipCore
import SevenZipKit
import SwiftUI
import UniformTypeIdentifiers

extension AppModel {
    // MARK: - Taking work in

    /// What a set of URLs means: archives (by extension or, when enabled, by
    /// content) and everything else, each in their original relative order.
    private struct ArchiveClassification: Sendable {
        var archives: [URL]
        var others: [URL]
    }

    /// Extension first; then, for non-directory files and only when the
    /// preference allows it, the archive's signature checked off the main
    /// actor. Directories are never sniffed.
    private func classifyArchives(_ urls: [URL]) async -> ArchiveClassification {
        let detectsContent = preferences.detectsArchiveContent
        return await Task.detached(priority: .userInitiated) {
            var classification = ArchiveClassification(archives: [], others: [])
            for url in urls {
                if ArchiveNaming.looksLikeArchive(url) {
                    classification.archives.append(url)
                } else if detectsContent, !ArchiveNaming.isDirectory(url),
                    ArchiveContent.hasArchiveSignature(at: url)
                {
                    classification.archives.append(url)
                } else {
                    classification.others.append(url)
                }
            }
            return classification
        }.value
    }

    /// Decides what a set of dropped or opened items means.
    ///
    /// Everything recognisable as an archive extracts; anything else — a
    /// folder, a document, a mixed selection — goes to the compress sheet.
    func accept(_ urls: [URL]) async {
        let urls = urls.filter { $0.isFileURL }
        guard !urls.isEmpty else { return }

        let classification = await classifyArchives(urls)
        if classification.others.isEmpty {
            extract(urls, inProgressWindow: true, terminateWhenDone: true, fromFinder: true)
        } else {
            await beginCompression(of: urls)
        }
    }

    /// A drop on the main window outside the "create archive" area. Nothing
    /// starts on a drop: archives join the "extract" list and anything else
    /// joins the "create archive" one, each waiting for its button.
    func acceptDrop(_ urls: [URL]) async {
        let urls = urls.filter { $0.isFileURL }
        let classification = await classifyArchives(urls)
        stageArchives(classification.archives)
        stage(classification.others)
    }

    /// Files opened from the Finder: the Dock icon, a double-click, "Open
    /// With". Unlike a drop, what this means is a preference.
    func open(_ urls: [URL]) async {
        let urls = urls.filter { $0.isFileURL }
        let (directories, files) = await Task.detached(priority: .userInitiated) {
            var directories: [URL] = []
            var files: [URL] = []
            for url in urls {
                if ArchiveNaming.isDirectory(url) { directories.append(url) } else { files.append(url) }
            }
            return (directories, files)
        }.value
        if preferences.openAction == .browse, !files.isEmpty, directories.isEmpty {
            browse(files)
            return
        }
        if preferences.openAction == .extract {
            if !files.isEmpty {
                extract(
                    files, placement: .preference, inProgressWindow: true,
                    terminateWhenDone: true, fromFinder: true)
            }
            if !directories.isEmpty {
                await beginCompression(of: directories)
            }
            return
        }
        await accept(urls)
    }

    /// An item chosen from the Finder's 7zzUI menu. Unlike `open`, the
    /// person has already said what they want: no preference applies.
    func perform(_ request: FinderHandoff) async {
        let urls = request.urls
        guard !urls.isEmpty, await reachFolders(around: urls) else { return }
        switch request.action {
        case .extract:
            extract(urls, inProgressWindow: true, terminateWhenDone: true, fromFinder: true)
        case .forceExtract:
            extract(
                urls, placement: .preference, inProgressWindow: true,
                terminateWhenDone: true, fromFinder: true)
        case .extractTo:
            extract(urls, placement: .ask, inProgressWindow: true, terminateWhenDone: true, fromFinder: true)
        case .extractHere:
            extract(urls, placement: .beside, inProgressWindow: true, terminateWhenDone: true, fromFinder: true)
        case .extractToFolder:
            extract(urls, placement: .besideInFolder, inProgressWindow: true, terminateWhenDone: true, fromFinder: true)
        case .browse:
            browse(urls)
        case .test:
            show(.main)
            test(urls)
        case .compress:
            await beginCompression(of: urls)
        case .compress7z, .compressZip:
            guard let format = request.action.quickFormat else { return }
            await compressWithoutAsking(urls, format: format)
        case .checksums:
            show(.checksums(ChecksumTarget(urls: urls)))
        }
    }

    /// The Finder menu hands over paths, not files: nothing came with them
    /// that opens the sandbox. What does is a grant for the folder they are
    /// in — remembered, so each folder (or any folder above it) asks once.
    /// The same grant lets an extraction or a new archive land beside them.
    private func reachFolders(around urls: [URL]) async -> Bool {
        let folders = Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL })
        for folder in folders.sorted(by: { $0.path < $1.path }) {
            if await FolderAccess.shared.prepare(folder) { continue }
            NSApp.activate()
            let hint = String(
                localized:
                    "Or allow your home folder once in Settings › Permissions and 7zzUI will not ask again for anything inside it."
            )
            let message =
                String(
                    localized:
                        "7zzUI needs your permission to use the folder “\(folder.lastPathComponent)”. Choose it, or a folder that contains it — your home folder, for instance — and 7zzUI will not ask again for anything inside."
                ) + " " + hint
            guard await askWritableFolder(message: message, suggesting: folder) != nil else { return false }
            guard await FolderAccess.shared.prepare(folder) else {
                let alert = NSAlert()
                alert.messageText = String(localized: "That folder does not contain “\(folder.lastPathComponent)”.")
                alert.informativeText = String(localized: "Choose the folder itself, or one of the folders it is in.")
                alert.runModal()
                return false
            }
        }
        return true
    }

    func browse(_ urls: [URL]) {
        for url in urls { show(.browser(BrowserTarget(url: url))) }
    }

    func extract(
        _ urls: [URL], placement: ExtractPlacement = .preference,
        inProgressWindow: Bool? = nil, terminateWhenDone: Bool = false,
        fromFinder: Bool = false
    ) {
        guard !urls.isEmpty else { return }
        if terminateWhenDone && !hasOtherVisibleWindows {
            shouldTerminateAfterProgress = true
        }
        let jobs = queue.enqueue(urls.map { .extract(archive: $0, placement: placement, fromFinder: fromFinder) })
        if shouldPresentProgressWindow(explicit: inProgressWindow) {
            presentInProgressWindow(jobs)
        }
    }

    func beginCompression(of urls: [URL]) async {
        guard !urls.isEmpty else { return }
        show(.main)
        await presentDraft { await CompressionDraft.make(sources: urls, preferences: self.preferences) }
    }

    /// Working out a draft looks at the disk, so another request may come in
    /// meanwhile: the sheet is for the last one.
    private func presentDraft(_ make: () async -> CompressionDraft) async {
        compressionRequest += 1
        let request = compressionRequest
        let draft = await make()
        if request == compressionRequest { compressionDraft = draft }
    }

    /// The Finder's "Add to 7z Archive": the profile last used, the name
    /// the sheet would have suggested, and no sheet. No password, since
    /// asking for one is what the sheet is for; "Compress…" is still there.
    func compressWithoutAsking(_ urls: [URL], format: String) async {
        guard !urls.isEmpty else { return }
        let draft = await CompressionDraft.make(sources: urls, preferences: preferences, format: format)
        // Not offered for this selection or this engine: let the sheet explain.
        guard draft.formatName == format else {
            show(.main)
            await presentDraft { draft }
            return
        }
        if isMainWindowOpen { show(.main) }
        let presentProgress = shouldPresentProgressWindow()
        if presentProgress && !hasOtherVisibleWindows {
            shouldTerminateAfterProgress = true
        }
        let jobs = queue.enqueue([.compress(draft.request)])
        if presentProgress {
            presentInProgressWindow(jobs)
        }
    }

    func startCompression(_ draft: CompressionDraft) {
        preferences.profileID = draft.profileID
        preferences.defaultFormat = draft.formatName
        let jobs = queue.enqueue([.compress(draft.request)])
        if compressionDraft === draft { compressionDraft = nil }
        // Only once the archive is on its way: cancelling the sheet keeps
        // the gathered items for another try.
        if draft.sources == stagedItems { stagedItems = [] }
        if shouldPresentProgressWindow() {
            presentInProgressWindow(jobs)
        }
    }

    func test(_ urls: [URL]) {
        queue.enqueue(urls.map { .test(archive: $0) })
    }
}
