//
//  ArchiveBrowser+Preview.swift
//  7zzUI
//
//  Unpacking entries to the scratch folder: previews, and the copies
//  kept for a second look.
//

import AppKit
import Foundation
import Observation
import SevenZipKit

extension ArchiveBrowser {
    // MARK: - Preview

    /// How many files a multiple selection may unpack just for a look. A
    /// stray Select All should not pull a whole archive into the scratch
    /// folder before anyone has seen a single page.
    static let previewLimit = 50

    /// Unpacks one file to the scratch folder and hands it to Quick Look.
    func preview(_ node: ArchiveNode) async {
        guard !node.isDirectory, let level = current else { return }
        guard let file = await extractForViewing(node, in: level) else { return }
        previewURLs = [file]
        previewURL = file
    }

    /// The selected file, for the space bar.
    var previewableSelection: ArchiveNode? {
        guard selection.count == 1, let id = selection.first,
            let node = current?.tree.node(id), !node.isDirectory
        else { return nil }
        return node
    }

    /// The selected files, in the tree's own order, capped at `previewLimit`.
    /// Selected folders are left out: Quick Look pages through files.
    var previewableNodes: [ArchiveNode] {
        guard !selection.isEmpty, let level = current else { return [] }
        return level.tree.files(in: selection, limit: Self.previewLimit)
    }

    /// The space bar's look at a selection: one file as before, several
    /// unpacked and handed over together so Quick Look can page through them.
    /// `nodes` is `previewableNodes`, from a caller that has it already.
    func previewSelection(_ nodes: [ArchiveNode]? = nil) async {
        guard let level = current else { return }
        if selection.count == 1, let id = selection.first, let node = level.tree.node(id) {
            await preview(node)
            return
        }
        var urls: [URL] = []
        for node in nodes ?? previewableNodes {
            // The level as it is now: a password given for the first file is
            // on it, and must not be asked for again by the next one. Gone
            // altogether, the window has moved on.
            guard let current = levels.first(where: { $0.id == level.id }) else { return }
            problem = nil
            if let file = await extractForViewing(node, in: current) {
                urls.append(file)
            } else if problem == nil {
                // Turned down, not failed: asking once more per file would
                // make Cancel mean "next".
                return
            }
        }
        guard !urls.isEmpty else { return }
        previewURLs = urls
        previewURL = urls.first
    }

    /// Drops the saved password the archive was opened with once the engine
    /// has turned it down, so it is not tried again next time.
    func discardStaleKeychainPassword(_ rejected: String?) async {
        guard let rejected, rejected == loadedKeychainPassword else { return }
        loadedKeychainPassword = nil
        await PasswordStore.discard(for: url)
    }

    /// Forgets what was unpacked and deletes it: after an edit its indexes
    /// mean other entries, and nothing would ever reference the files again.
    func discardExtracted() {
        let root = scratch.standardizedFileURL.pathComponents
        let folders = Set(
            extracted.values.compactMap { url -> URL? in
                let parts = url.standardizedFileURL.pathComponents
                guard parts.count > root.count, Array(parts.prefix(root.count)) == root else { return nil }
                return scratch.appending(component: parts[root.count], directoryHint: .isDirectory)
            })
        extracted = [:]
        previewURLs = []
        guard !folders.isEmpty else { return }
        if readers > 0 {
            deferredDeletions.append(contentsOf: folders)
            return
        }
        Task.detached { for folder in folders { try? FileManager.default.removeItem(at: folder) } }
    }

    /// Unpacks `node` into the scratch folder, asking for a password when
    /// the entry needs one, and returns what arrived: the file, or for a
    /// folder the folder with everything beneath it. `nil` means it did not
    /// happen, and when that was not the person's own choice, `problem` says
    /// why.
    func extractForViewing(_ node: ArchiveNode, in level: Level) async -> URL? {
        let indexes = level.tree.entryIndexes(for: [node.id])
        guard node.isDirectory || !indexes.isEmpty else { return nil }
        let key = "\(level.id)/\(node.id)"
        if let cached = extracted[key],
            FileManager.default.fileExists(atPath: cached.path(percentEncoded: false))
        {
            return cached
        }

        let folder = scratch.appending(
            component: "\(level.id.uuidString.prefix(8))-\(node.id)",
            directoryHint: .isDirectory)
        // A folder keeps the path it has in the archive, so a folder only
        // implied by the paths beneath it arrives with its name all the same.
        let expected =
            node.isDirectory
            ? folder.appending(path: node.path, directoryHint: .isDirectory)
            : folder.appending(component: node.name)
        if indexes.isEmpty {
            // A folder with nothing in it: nothing for the engine to do.
            do {
                try FileManager.default.createDirectory(at: expected, withIntermediateDirectories: true)
            } catch {
                problem = String(
                    localized: "“\(node.name)” could not be unpacked: \(error.localizedDescription.lowercased())")
                return nil
            }
            extracted[key] = expected
            return expected
        }

        var password = level.password
        var incorrect = false
        if password == nil, node.subtree.contains(where: \.isEncrypted) {
            guard let answer = await askPassword(for: node.name, incorrect: false) else { return nil }
            password = answer.password
        }

        while true {
            let activity = BrowserActivity(title: String(localized: "Unpacking “\(node.name)”"))
            let attempt = password
            let threadLimit = preferences.maxThreadsPerOperation
            let result: Result<ArchiveOutcome, any Error> = await perform(activity) {
                try await level.archive.extract(
                    indexes, to: folder,
                    paths: node.isDirectory ? .fullPaths : .flatten,
                    overwrite: .overwrite,
                    threadLimit: threadLimit,
                    password: self.provider(attempt),
                    onProgress: self.progressSink(activity))
            }
            switch result {
            case .success(let outcome) where outcome.entryErrors.isEmpty:
                remember(password, for: level)
                // The entry lands under its own name — unless the filesystem
                // would not take that name and the engine had to change it.
                // A flattened file is then the one thing in the folder.
                var arrived = expected
                if !FileManager.default.fileExists(atPath: expected.path(percentEncoded: false)) {
                    guard !node.isDirectory,
                        let only =
                            (try? FileManager.default.contentsOfDirectory(
                                at: folder, includingPropertiesForKeys: nil))?.first
                    else {
                        problem = String(localized: "“\(node.name)” could not be unpacked under its own name.")
                        return nil
                    }
                    arrived = only
                }
                extracted[key] = arrived
                return arrived
            case .success(let outcome):
                let reason =
                    outcome.entryErrors.first?.archiveDescription.lowercased()
                    ?? String(localized: "unknown error")
                problem = String(localized: "“\(node.name)” could not be unpacked: \(reason).")
                return nil
            case .failure(let error) where error.isPasswordProblem:
                if level.id == levels.first?.id {
                    await discardStaleKeychainPassword(password)
                }
                incorrect = true
                guard let answer = await askPassword(for: node.name, incorrect: incorrect) else { return nil }
                password = answer.password
            case .failure(let error) where error is CancellationError || error.sevenZipCode == .cancelled:
                return nil
            case .failure(let error):
                problem = String(
                    localized: "“\(node.name)” could not be unpacked: \(error.archiveDescription.lowercased()).")
                return nil
            }
        }
    }
}
