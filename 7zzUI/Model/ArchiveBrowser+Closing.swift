//
//  ArchiveBrowser+Closing.swift
//  7zzUI
//
//  Closing the window: stopping what runs, and deleting the scratch
//  folder when nothing reads it.
//

import AppKit
import Foundation
import Observation
import SevenZipKit

extension ArchiveBrowser {
    // MARK: - Closing

    /// Stops whatever is running and deletes the scratch folder — with it
    /// the undo history, which nothing could reach once the window is gone.
    func close() {
        activities.forEach { $0.cancel() }
        passwordPrompt?.cancel()
        cancelPendingWork()
        previewURL = nil
        for step in (editor?.undoSteps ?? []) + (editor?.redoSteps ?? []) {
            undoManager?.removeAllActions(withTarget: step.menuTarget)
        }
        isClosing = true
        guard !changedCopies.isEmpty else { return removeScratchWhenIdle() }
        Task {
            await offerChangedCopies()
            removeScratchWhenIdle()
        }
    }

    /// A drag calls this before asking for its file and `endReading()` once
    /// it has copied it, so closing the window cannot pull the file away.
    /// `false` when the window is already closing.
    func beginReading() -> Bool {
        guard !isClosing else { return false }
        readers += 1
        return true
    }

    func endReading() {
        readers -= 1
        if readers == 0 {
            if isClosing {
                removeScratchWhenIdle()
            } else {
                if !deferredDeletions.isEmpty {
                    let folders = deferredDeletions
                    deferredDeletions = []
                    Task.detached { for folder in folders { try? FileManager.default.removeItem(at: folder) } }
                }
                evictExtractedIfNeeded()
            }
        }
    }

    /// Deletes the scratch folder (and the undo history in it) once nothing
    /// reads it: edits have wound down after being cancelled, and no drag
    /// is still copying. Deleting at once raced both.
    private func removeScratchWhenIdle() {
        if readers == 0, pendingEdits == 0 { return removeScratch() }
        Task { @MainActor in
            while pendingEdits > 0, let chain = editChain {
                await chain.value
            }
            guard self.readers == 0, self.pendingEdits == 0 else { return }
            self.removeScratch()
        }
    }

    private func removeScratch() {
        FileManager.default.removeInBackground(scratch)
        editor?.discardHistory()
        deferredDeletions = []
    }

    /// Scratch folders of windows that never got to clean up — a crash, a
    /// force quit. Called once at launch, before any window can use the
    /// folder: the old folder is moved aside in one rename on the main actor,
    /// then deleted off the main actor along with anything an earlier
    /// unfinished sweep left behind. A window opened after launch has its own
    /// folder under the fresh root and is never touched.
    static func sweepAbandonedScratch(root: URL = scratchRoot) {
        let fileManager = FileManager.default
        let parent = root.deletingLastPathComponent()
        let prefix = "\(root.lastPathComponent).sweeping-"
        let doomed = parent.appending(
            component: "\(prefix)\(UUID().uuidString)", directoryHint: .isDirectory)
        // Not there, usually. If it only cannot be renamed, it has to go now:
        // in a moment a window may be using it.
        if (try? fileManager.moveItem(at: root, to: doomed)) == nil {
            try? fileManager.removeItem(at: root)
        }
        Task.detached(priority: .utility) {
            let items = try? FileManager.default.contentsOfDirectory(
                at: parent, includingPropertiesForKeys: nil)
            for item in items ?? [] where item.lastPathComponent.hasPrefix(prefix) {
                try? FileManager.default.removeItem(at: item)
            }
        }
    }

    nonisolated static var scratchRoot: URL {
        FileManager.default.temporaryDirectory.appending(component: "Browse", directoryHint: .isDirectory)
    }
}
