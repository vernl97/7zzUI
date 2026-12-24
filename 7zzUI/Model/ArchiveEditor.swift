//
//  ArchiveEditor.swift
//  7zzUI
//
//  Changing an archive file, safely and undoably.
//
//  The engine never edits an archive where it lies: it writes a complete new
//  one. So an edit here is three steps — write the new archive next to the
//  old, keep a copy of the old, swap the two — and undo is the same swap run
//  backwards. Until the swap, the person's file is untouched, which is what
//  lets a failed or cancelled edit simply not have happened.
//
//  The copies are clones on APFS: the same blocks, shared, until one side
//  changes. On other filesystems they are real copies, which for a large
//  archive on an external drive costs time and space — the price of an undo
//  that cannot lose the original.
//

import Foundation

/// Why an edit could not go ahead before it started.
nonisolated enum ArchiveEditError: LocalizedError {
    /// The sandbox will not let us write the folder the archive is in.
    case folderNotWritable(URL)
    /// Another app wrote to the archive since it was read.
    case changedOnDisk(URL)

    var errorDescription: String? {
        switch self {
        case .folderNotWritable(let folder):
            String(localized: "7zzUI is not allowed to write into “\(folder.lastPathComponent)”.")
        case .changedOnDisk(let url):
            String(
                localized:
                    "“\(url.lastPathComponent)” was changed outside this window, so nothing was done. The window now shows the current contents."
            )
        }
    }
}

@MainActor
final class ArchiveEditor {
    /// How much undo history is kept. The newest step is always kept, however
    /// big it is; only older snapshots are dropped.
    struct Limits: Sendable, Equatable {
        var maximumSteps: Int
        var maximumBytes: UInt64

        /// Every edit writes a whole new archive, so each snapshot ends up
        /// holding a full copy, clone or not. Room for several edits of a
        /// large archive, without filling the disk over a long session.
        static let standard = Limits(maximumSteps: 50, maximumBytes: 5 << 30)
    }

    /// One edit that can be taken back, or put back.
    struct Step {
        /// "Delete 3 Items", as the Edit menu will say it.
        let title: String
        /// The archive as it was on the other side of this step.
        let snapshot: URL
        /// Size of the snapshot file, measured off the main thread.
        let byteCount: UInt64
        /// The same through undo and redo; the Edit menu's entry for this step
        /// is registered on it, so that entry can be taken away on its own.
        var menuTarget = MenuTarget()
    }

    /// Nothing but an identity, for `UndoManager` to know a step by.
    final class MenuTarget {}

    let url: URL
    private let snapshots: URL
    private let limits: Limits
    private(set) var undoSteps: [Step] = []
    private(set) var redoSteps: [Step] = []
    /// The archive as this editor last saw it.
    private var stamp: FileStamp?

    /// `scratch` is the browser window's folder, and goes with it: an undo
    /// history outliving the window that shows it would be undo nobody can
    /// reach.
    init(url: URL, scratch: URL, limits: Limits = .standard) {
        self.url = url
        snapshots = scratch.appending(component: "undo", directoryHint: .isDirectory)
        self.limits = limits
        stamp = FileStamp(of: url)
        assert(
            !url.lastPathComponent.isEmpty && url.lastPathComponent != "/",
            "ArchiveEditor.init for \(url.path); an archive needs a file name to snapshot by")
    }

    var folder: URL { url.deletingLastPathComponent() }

    /// Runs `write` into a new file beside the archive and, if it succeeds,
    /// puts that file in the archive's place — keeping the old one to undo
    /// to. On failure nothing has changed, and the half-written file is gone.
    func apply(
        _ title: String,
        write: (URL) async throws -> ArchiveOutcome
    ) async throws -> (outcome: ArchiveOutcome, droppedSteps: [Step]) {
        try await checkUnchanged()
        let incoming = try await temporarySibling()
        let outcome: ArchiveOutcome
        do {
            outcome = try await write(incoming)
        } catch {
            await removeFile(incoming)
            throw error
        }

        // The snapshot can fail too (disk full, copy error); the finished
        // `incoming` file must not be left beside the person's archive then.
        let snapshot: URL
        let snapshotBytes: UInt64
        do {
            // Again: writing a large archive takes long enough for that.
            try await checkUnchanged()
            (snapshot, snapshotBytes) = try await snapshotOfCurrent()
        } catch {
            await removeFile(incoming)
            throw error
        }
        do {
            try await swapIn(incoming)
        } catch {
            await removeFile(incoming)
            discard(snapshot)
            throw error
        }
        undoSteps.append(Step(title: title, snapshot: snapshot, byteCount: snapshotBytes))
        clear(&redoSteps)
        let dropped = trimUndoSteps()
        assert(
            undoSteps.last?.snapshot == snapshot,
            "ArchiveEditor.apply; the edit just made must be the step undo() takes")
        assert(redoSteps.isEmpty, "ArchiveEditor.apply; a new edit leaves nothing to redo")
        assert(
            Set((undoSteps + redoSteps).map(\.snapshot)).count == undoSteps.count + redoSteps.count,
            "ArchiveEditor.apply; two steps sharing one snapshot would discard each other's copy")
        return (outcome, dropped)
    }

    /// Drops the oldest snapshots while the history is over either cap. The
    /// newest step is always kept, however big it is.
    private func trimUndoSteps() -> [Step] {
        var dropped: [Step] = []
        let maximumSteps = max(1, limits.maximumSteps)
        while undoSteps.count > maximumSteps
            || (undoSteps.count > 1
                && undoSteps.reduce(UInt64(0), { $0 + $1.byteCount }) > limits.maximumBytes)
        {
            let step = undoSteps.removeFirst()
            discard(step.snapshot)
            dropped.append(step)
        }
        assert(
            undoSteps.last?.snapshot != nil,
            "ArchiveEditor.trimUndoSteps; trimming must leave the newest step")
        return dropped
    }

    var canUndo: Bool { !undoSteps.isEmpty }
    var canRedo: Bool { !redoSteps.isEmpty }

    /// Puts back the archive as it was before the last edit, and returns
    /// that edit's title.
    @discardableResult
    func undo() async throws -> String? {
        try await step(back: true)
    }

    /// Does the last undone edit again.
    @discardableResult
    func redo() async throws -> String? {
        try await step(back: false)
    }

    /// Forgets the history and its copies, when the window closes.
    func discardHistory() {
        undoSteps = []
        redoSteps = []
        assert(
            undoSteps.isEmpty && redoSteps.isEmpty,
            "ArchiveEditor.discardHistory; a closed window must not vend undo or redo")
        FileManager.default.removeInBackground(snapshots)
    }

    // MARK: - Plumbing

    private func step(back: Bool) async throws -> String? {
        let stepCount = undoSteps.count + redoSteps.count
        guard let step = back ? undoSteps.last : redoSteps.last else { return nil }
        try await checkUnchanged()
        // The present becomes the other side's snapshot before it is replaced.
        // Checked first: if the folder is not writable there is nothing to
        // swap, and a snapshot taken beforehand would be left behind.
        let incoming = try await temporarySibling()
        let presentSnapshot: (url: URL, bytes: UInt64)
        do {
            presentSnapshot = try await snapshotOfCurrent()
        } catch {
            await removeFile(incoming)
            throw error
        }
        do {
            try await clone(step.snapshot, to: incoming)
            try await swapIn(incoming)
        } catch {
            await removeFile(incoming)
            discard(presentSnapshot.url)
            throw error
        }
        assert(
            Set((undoSteps + redoSteps).map(\.snapshot)).count == stepCount,
            "ArchiveEditor.step(back: \(back)); snapshots must be unique, or discarding one step would delete another's copy"
        )
        discard(step.snapshot)
        let reverse = Step(
            title: step.title, snapshot: presentSnapshot.url, byteCount: presentSnapshot.bytes,
            menuTarget: step.menuTarget)
        if back {
            undoSteps.removeLast()
            redoSteps.append(reverse)
        } else {
            redoSteps.removeLast()
            undoSteps.append(reverse)
        }
        assert(
            undoSteps.count + redoSteps.count == stepCount,
            "ArchiveEditor.step(back: \(back)); stepping moves one step across, never creates or drops one")
        assert(
            back ? redoSteps.last?.snapshot == presentSnapshot.url : undoSteps.last?.snapshot == presentSnapshot.url,
            "ArchiveEditor.step(back: \(back)); the state just left must be saved for the return trip")
        assert(
            back ? redoSteps.last?.title == step.title : undoSteps.last?.title == step.title,
            "ArchiveEditor.step(back: \(back)); the moved step keeps its title for the opposite menu item")
        return step.title
    }

    /// A name next to the archive that nothing occupies. Beside it rather
    /// than in a temporary folder so the final swap is a rename on one
    /// volume — atomic — and not a copy across two.
    private func temporarySibling() async throws -> URL {
        guard await FolderAccess.shared.prepare(folder) else {
            throw ArchiveEditError.folderNotWritable(folder)
        }
        let prefix = ".\(url.lastPathComponent).7zzUI-"
        await Self.removeLeftovers(named: prefix, in: folder)
        let sibling = folder.appending(component: prefix + UUID().uuidString.prefix(8))
        assert(
            sibling.deletingLastPathComponent() == folder,
            "ArchiveEditor.temporarySibling; the incoming file must sit beside the archive so the swap is one rename")
        assert(
            sibling != url,
            "ArchiveEditor.temporarySibling; the incoming file must never be the archive itself")
        return sibling
    }

    private func checkUnchanged() async throws {
        let url = url
        let now = await Task.detached(priority: .userInitiated) { FileStamp(of: url) }.value
        guard now == stamp else { throw ArchiveEditError.changedOnDisk(url) }
    }

    /// Half-written archives an edit left behind when the app was killed under
    /// it. Only old ones: another window may be writing one right now.
    nonisolated static func removeLeftovers(
        named prefix: String, in folder: URL, olderThan age: TimeInterval = 24 * 60 * 60
    ) async {
        await Task.detached(priority: .utility) {
            let limit = Date.now.addingTimeInterval(-age)
            let names =
                (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
            for name in names where name.hasPrefix(prefix) && name.count == prefix.count + 8 {
                let file = folder.appending(component: name)
                let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
                guard values?.isRegularFile == true, let modified = values?.contentModificationDate,
                    modified < limit
                else { continue }
                try? FileManager.default.removeItem(at: file)
            }
        }.value
    }

    private func snapshotOfCurrent() async throws -> (url: URL, bytes: UInt64) {
        let snapshot = snapshots.appending(component: UUID().uuidString, directoryHint: .isDirectory)
            .appending(component: url.lastPathComponent)
        let snapshotFolder = snapshot.deletingLastPathComponent()
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(
                at: snapshotFolder,
                withIntermediateDirectories: true)
        }.value
        let bytes = try await clone(url, to: snapshot)
        assert(
            snapshot.lastPathComponent == url.lastPathComponent,
            "ArchiveEditor.snapshotOfCurrent; a snapshot keeps the archive's name inside its own folder")
        assert(
            snapshot.deletingLastPathComponent().deletingLastPathComponent() == snapshots,
            "ArchiveEditor.snapshotOfCurrent; snapshots live under the undo folder discardHistory removes")
        return (snapshot, bytes)
    }

    /// Removes a half-written sibling off the main actor on a failure path.
    private func removeFile(_ url: URL) async {
        await Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: url)
        }.value
    }

    /// `copyItem` clones on APFS and copies elsewhere. Off the main actor,
    /// because elsewhere can take a while. Returns the snapshot's byte size,
    /// measured there too.
    @discardableResult
    private func clone(_ source: URL, to destination: URL) async throws -> UInt64 {
        assert(source != destination, "ArchiveEditor.clone; copying a file onto itself can only fail")
        return try await Task.detached(priority: .userInitiated) {
            try FileManager.default.copyItem(at: source, to: destination)
            let attributes = try? FileManager.default.attributesOfItem(
                atPath: destination.path(percentEncoded: false))
            return (attributes?[.size] as? NSNumber)?.uint64Value ?? 0
        }.value
    }

    /// Replaces the archive with `incoming`, atomically, off the main actor.
    /// The archive keeps its identity as far as the Finder is concerned:
    /// same name, same place, same tags.
    private func swapIn(_ incoming: URL) async throws {
        assert(
            incoming.deletingLastPathComponent() == folder,
            "ArchiveEditor.swapIn; replacing across folders would not be the atomic same-volume rename")
        assert(incoming != url, "ArchiveEditor.swapIn; an archive cannot be swapped with itself")
        let destination = url
        try await Task.detached(priority: .userInitiated) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: incoming)
        }.value
        stamp = FileStamp(of: url)
    }

    private func clear(_ steps: inout [Step]) {
        for step in steps { discard(step.snapshot) }
        steps = []
        assert(steps.isEmpty, "ArchiveEditor.clear; a cleared stack must stay empty")
    }

    /// Each snapshot has a folder of its own, so it can keep the archive's
    /// name; the folder goes with it.
    private func discard(_ snapshot: URL) {
        assert(
            snapshot.lastPathComponent == url.lastPathComponent,
            "ArchiveEditor.discard; only a snapshot of this archive may be discarded")
        assert(
            snapshot.deletingLastPathComponent().deletingLastPathComponent() == snapshots,
            "ArchiveEditor.discard; the folder removed with a snapshot must be its own, under undo, never the archive's folder"
        )
        FileManager.default.removeInBackground(snapshot.deletingLastPathComponent())
    }
}
