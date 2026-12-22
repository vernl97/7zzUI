//
//  BackgroundRemoval.swift
//  7zzUI
//

import Foundation

nonisolated extension FileManager {
    /// Deletes a folder without waiting for it: one rename, so the path is
    /// free when this returns, then the slow part in the background. For our
    /// own scratch folders; what a quit leaves behind goes at the next launch.
    func removeInBackground(_ folder: URL) {
        let doomed = folder.deletingLastPathComponent().appending(
            component: ".removing-\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try moveItem(at: folder, to: doomed)
        } catch {
            // Not there, usually. Never later: the path may be in use again.
            try? removeItem(at: folder)
            return
        }
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: doomed) }
    }
}
