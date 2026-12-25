//
//  ArchiveBrowser+Editing.swift
//  7zzUI
//
//  Changing the archive on screen: what can be edited, the edits
//  themselves, and undoing them.
//

import AppKit
import Foundation
import Observation
import SevenZipKit

extension ArchiveBrowser {
    // MARK: - Editing

    /// Why the archive on screen cannot be changed, or `nil` when it can.
    var editBlockedReason: String? {
        guard let level = current else { return String(localized: "nothing is open") }
        if levels.count > 1 || level.archive.parent != nil {
            return String(localized: "this archive is inside another one")
        }
        // The engine's reasons are English sentences; the catalog carries
        // each one it can give.
        if let reason = level.archive.reasonNotModifiable {
            return String(localized: String.LocalizationValue(reason))
        }
        // A compressor holds one stream, not a list of entries to edit.
        if Self.compressorFormats.contains(level.archive.formatName) {
            return String(localized: "a \(level.archive.formatName) file holds a single stream")
        }
        return nil
    }

    var canEdit: Bool { editBlockedReason == nil && activity == nil }

    /// Removes the selected entries — a folder with everything in it.
    func delete(_ ids: Set<ArchiveNode.ID>) async {
        guard let tree = current?.tree else { return }
        let indexes = tree.entryIndexes(for: ids)
        guard !indexes.isEmpty else { return }
        let title =
            ids.count == 1
            ? String(localized: "Delete “\(tree.node(ids.first!)?.name ?? "")”")
            : String(localized: "Delete \(ids.count) Items")
        let threadLimit = preferences.maxThreadsPerOperation
        await edit(title) { archive, destination, password, activity in
            try await archive.writeDeleting(
                indexes, to: destination, password: password,
                threadLimit: threadLimit,
                onProgress: self.progressSink(activity))
        }
    }

    /// Whether `name` would do as a new name for `node`: not empty, one path
    /// component, and not already a sibling's.
    func validateNewName(_ name: String, for node: ArchiveNode) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return String(localized: "A name cannot be empty.") }
        if trimmed.contains("/") { return String(localized: "A name cannot contain “/”.") }
        if trimmed == "." || trimmed == ".." { return String(localized: "That name is reserved.") }
        // Asked on every keystroke, so only the folder's own contents are
        // looked at: nothing outside it can have the same path.
        if trimmed != node.name, let tree = current?.tree,
            tree.siblings(of: node).contains(where: { $0.name == trimmed && $0.id != node.id })
        {
            return String(localized: "“\(trimmed)” is already taken.")
        }
        return nil
    }

    /// Renames `node`, and for a folder every entry beneath it: an archive
    /// has no folders to rename, only paths that begin the same way.
    func rename(_ node: ArchiveNode, to name: String) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let tree = current?.tree, name != node.name, validateNewName(name, for: node) == nil
        else { return }
        let newPath = Self.path(replacingLastComponentOf: node.path, with: name)
        // Off the main actor: a folder can hold every entry there is.
        let renames = await Task.detached(priority: .userInitiated) { tree.renames(of: node, to: newPath) }.value
        // The indexes are those of this tree, not of one that replaced it.
        guard !renames.isEmpty, current?.tree.childOrder === tree.childOrder else { return }
        let threadLimit = preferences.maxThreadsPerOperation
        await edit(String(localized: "Rename “\(node.name)”")) { archive, destination, password, activity in
            try await archive.writeRenaming(
                renames, to: destination, password: password,
                threadLimit: threadLimit,
                onProgress: self.progressSink(activity))
        }
    }

    /// Adds files and folders from disk into `folder`, or the root. What
    /// happens to a name already taken is the "only replace older" setting.
    func add(_ sources: [URL], into folder: ArchiveNode?) async {
        guard !sources.isEmpty, let level = current else { return }
        let folderPath = folder.map { $0.isDirectory ? $0.path : ($0.path as NSString).deletingLastPathComponent } ?? ""
        let onlyIfNewer = preferences.onlyReplaceOlder
        let title =
            sources.count == 1
            ? String(localized: "Add “\(sources[0].lastPathComponent)”")
            : String(localized: "Add \(sources.count) Items")

        // New entries in an encrypted archive should be encrypted too, and
        // that takes the password up front: the engine will not ask for the
        // one it encrypts with.
        var password = level.password
        if password == nil, level.archive.hasEncryptedEntries {
            guard let answer = await askPassword(for: level.title, incorrect: false) else { return }
            password = answer.password
        }

        let threadLimit = preferences.maxThreadsPerOperation
        let scope = queue.securityScope
        await edit(title, password: password) { archive, destination, password, activity in
            try await withSecurityScopedAccess(to: sources, scope: scope) {
                try await archive.writeAdding(
                    sources, inFolder: folderPath, onlyIfNewer: onlyIfNewer,
                    to: destination, password: password,
                    threadLimit: threadLimit,
                    onProgress: self.progressSink(activity))
            }
        }
    }

    /// Takes back the last edit. What ⌘Z does, by way of the window's undo
    /// manager; callable directly as well.
    func undo() async { await history(back: true) }
    func redo() async { await history(back: false) }

    var canUndo: Bool { editor?.canUndo ?? false }
    var canRedo: Bool { editor?.canRedo ?? false }

    /// Runs one edit: ask for what it needs, write, swap, reopen, remember
    /// how to undo it.
    private func edit(
        _ title: String, password initial: String? = nil,
        // `write` gets its own activity: by the time it reports progress a
        // preview may have started, and `self.activity` would be that one.
        write: @escaping @MainActor (Archive, URL, String?, BrowserActivity) async throws -> ArchiveOutcome
    ) async {
        await serialized {
            guard self.editBlockedReason == nil, let editor = self.editor,
                let level = self.levels.first
            else { return }
            var password = initial ?? level.password
            while true {
                let activity = BrowserActivity(title: title)
                let attempt = password
                let result: Result<(outcome: ArchiveOutcome, droppedSteps: [ArchiveEditor.Step]), any Error> =
                    await self.perform(activity) {
                        try await editor.apply(title) { destination in
                            try await write(level.archive, destination, attempt, activity)
                        }
                    }
                switch result {
                case .success(let applied):
                    await self.dropSavedPassword(disprovedBy: password)
                    await self.reopen(password: password)
                    self.forgetHistory(of: applied.droppedSteps)
                    if let step = editor.undoSteps.last { self.registerHistory(step, back: true) }
                    return
                case .failure(ArchiveEditError.folderNotWritable(let folder)):
                    guard let interaction = self.interaction,
                        await interaction.askWritableFolder(
                            message: String(
                                localized:
                                    "To change “\(level.title)”, 7zzUI needs permission to write into the folder it is in. Choose “\(folder.lastPathComponent)”."
                            ),
                            suggesting: folder) != nil,
                        await FolderAccess.shared.prepare(folder)
                    else {
                        self.problem = ArchiveEditError.folderNotWritable(folder).localizedDescription
                        return
                    }
                case .failure(ArchiveEditError.changedOnDisk):
                    await self.reloadAfterOutsideChange()
                    return
                case .failure(let error) where error.isPasswordProblem:
                    guard let answer = await self.askPassword(for: level.title, incorrect: password != nil)
                    else { return }
                    password = answer.password
                case .failure(let error) where error is CancellationError || error.sevenZipCode == .cancelled:
                    return
                case .failure(let error):
                    self.problem = String(
                        localized:
                            "\(title) did not work: \(error.archiveDescription.lowercased()). The archive has not been changed."
                    )
                    return
                }
            }
        }
    }

    private func history(back: Bool) async {
        await serialized {
            guard let editor = self.editor,
                back ? editor.canUndo : editor.canRedo
            else { return }
            let title = (back ? editor.undoSteps.last : editor.redoSteps.last)?.title ?? ""
            let activity = BrowserActivity(
                title: back ? String(localized: "Undoing \(title)") : String(localized: "Redoing \(title)"))
            let result = await self.perform(activity) {
                try await back ? editor.undo() : editor.redo()
            }
            switch result {
            case .success:
                await self.reopen(password: self.levels.first?.password)
            case .failure(ArchiveEditError.changedOnDisk):
                await self.reloadAfterOutsideChange()
            case .failure(let error):
                self.problem =
                    back
                    ? String(localized: "Could not undo \(title): \(error.localizedDescription)")
                    : String(localized: "Could not redo \(title): \(error.localizedDescription)")
                // History that did not replay is history that cannot be
                // trusted to replay later either.
                self.forgetHistory(of: editor.undoSteps + editor.redoSteps)
            }
        }
    }

    /// Tells the window's undo manager how to reverse what just happened.
    /// Registered from inside an undo, the same call becomes the redo —
    /// which is how UndoManager wants it done.
    private func registerHistory(_ step: ArchiveEditor.Step, back: Bool) {
        guard let undoManager else { return }
        // UndoManager does not retain its targets; the action holds on to it.
        undoManager.registerUndo(withTarget: step.menuTarget) { [weak self, target = step.menuTarget] _ in
            guard let self, !self.forgottenMenuTargets.contains(where: { $0 === target }) else { return }
            self.registerHistory(step, back: !back)
            Task { await self.history(back: back) }
        }
        undoManager.setActionName(step.title)
    }

    /// Takes away the menu entries of steps that can no longer be replayed,
    /// leaving every other one, the text fields' included, where it is.
    ///
    /// UndoManager cannot remove actions while a group is open, and it keeps
    /// one open from the first thing registered until the next click or key.
    /// Ending that group here would crash when the event ends it again. So an
    /// entry that cannot go yet goes with the next edit, and until then does
    /// nothing when chosen.
    func forgetHistory(of steps: [ArchiveEditor.Step]) {
        forgottenMenuTargets += steps.map(\.menuTarget)
        guard let undoManager, undoManager.groupingLevel == 0 else { return }
        for target in forgottenMenuTargets { undoManager.removeAllActions(withTarget: target) }
        forgottenMenuTargets = []
    }

    /// Something else wrote to the archive while it was open here. An edit of
    /// the old contents, or an undo to them, would silently throw that away:
    /// show what is there now, and let the person decide again.
    private func reloadAfterOutsideChange() async {
        if let editor {
            forgetHistory(of: editor.undoSteps + editor.redoSteps)
            editor.discardHistory()
        }
        let changed = ArchiveEditor(url: url, scratch: scratch, limits: editorLimits)
        await reopen(password: levels.first?.password)
        editor = changed
        problem = ArchiveEditError.changedOnDisk(url).localizedDescription
    }

    /// Reads the archive again after the file under it changed. The stack
    /// goes back to the root, and anything unpacked from the old file is
    /// forgotten: its indexes no longer mean the same entries.
    private func reopen(password: String?) async {
        do {
            let archive = try await Archive.open(url, password: provider(password))
            var level = await makeLevel(
                archive, title: url.lastPathComponent,
                password: password, isInPlace: false)
            // Stay in the folder that was open, or as near it as still exists.
            var folder = levels.first?.folderPath ?? ""
            while !folder.isEmpty, level.tree.folder(at: folder) == nil {
                folder = (folder as NSString).deletingLastPathComponent
            }
            level.folderPath = folder
            // The old stacks name entries by indexes that have moved.
            withoutHistory { levels = [level] }
            backHistory = []
            forwardHistory = []
            selection = []
            previewURL = nil
            discardExtracted()
            resort()
        } catch {
            phase = .failed(error.archiveDescription)
        }
    }

    @discardableResult
    func serialized<T: Sendable>(_ work: @escaping @MainActor () async -> T) async -> T {
        let previous = editChain
        pendingEdits += 1
        let next = Task { @MainActor in
            await previous?.value
            defer { pendingEdits -= 1 }
            return await work()
        }
        editChain = Task { _ = await next.value }
        return await next.value
    }

    nonisolated static func path(replacingLastComponentOf path: String, with name: String) -> String {
        let parent = (path as NSString).deletingLastPathComponent
        return parent.isEmpty ? name : parent + "/" + name
    }
}
