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
        removeScratchWhenIdle()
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
        // Nothing reading: move aside at once (so `scratch` is gone as the
        // window closes) and delete the tree off the main actor.
        if readers == 0, pendingEdits == 0 {
            let doomed = Self.scratchRoot.appending(
                component: ".removing-\(UUID().uuidString)",
                directoryHint: .isDirectory)
            let moved = (try? FileManager.default.moveItem(at: scratch, to: doomed)) != nil
            editor?.discardHistory()
            deferredDeletions = []
            if moved {
                Task.detached { try? FileManager.default.removeItem(at: doomed) }
            }
            return
        }
        Task { @MainActor in
            while pendingEdits > 0, let chain = editChain {
                await chain.value
            }
            guard self.readers == 0, self.pendingEdits == 0 else { return }
            self.editor?.discardHistory()
            self.deferredDeletions = []
            let root = self.scratch
            await Task.detached { try? FileManager.default.removeItem(at: root) }.value
        }
    }

    /// Scratch folders of windows that never got to clean up — a crash, a
    /// force quit. Called once at launch.
    static func sweepAbandonedScratch() {
        try? FileManager.default.removeItem(at: scratchRoot)
    }

    nonisolated static var scratchRoot: URL {
        FileManager.default.temporaryDirectory.appending(component: "Browse", directoryHint: .isDirectory)
    }
}
