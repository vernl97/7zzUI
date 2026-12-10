//
//  Archive+Rewriting.swift
//  7zzUI
//
//  Writing a new archive without, renamed, or with added entries.
//

import Foundation
@preconcurrency import SevenZipKit

nonisolated extension Archive {
    // MARK: Rewriting
    //
    // Each writes a whole new archive to `destination` and leaves this one
    // alone; `ArchiveEditor` is what swaps the files and keeps the undo.

    /// Writes this archive without the entries in `indexes` to `destination`.
    @discardableResult
    public func writeDeleting(
        _ indexes: IndexSet, to destination: URL, password: String? = nil,
        onProgress: ProgressObserver? = nil
    ) async throws -> ArchiveOutcome {
        try await run { archive, progress in
            var outcome: SZKOutcome?
            try archive.writeDeleting(
                indexes, to: destination, password: password,
                progress: progress, outcome: &outcome)
            return outcome
        } onProgress: {
            onProgress?($0)
        }
    }

    /// Writes this archive with the entries in `newPaths` renamed.
    @discardableResult
    public func writeRenaming(
        _ newPaths: [Int: String], to destination: URL, password: String? = nil,
        onProgress: ProgressObserver? = nil
    ) async throws -> ArchiveOutcome {
        let boxed = Dictionary(uniqueKeysWithValues: newPaths.map { (NSNumber(value: $0.key), $0.value) })
        return try await run { archive, progress in
            var outcome: SZKOutcome?
            try archive.writeRenaming(
                boxed, to: destination, password: password,
                progress: progress, outcome: &outcome)
            return outcome
        } onProgress: {
            onProgress?($0)
        }
    }

    /// Writes this archive with `sources` added under `folder`.
    @discardableResult
    public func writeAdding(
        _ sources: [URL], inFolder folder: String, onlyIfNewer: Bool = false,
        to destination: URL, password: String? = nil,
        onProgress: ProgressObserver? = nil
    ) async throws -> ArchiveOutcome {
        try await run { archive, progress in
            var outcome: SZKOutcome?
            try archive.writeAdding(
                sources, inFolder: folder, onlyIfNewer: onlyIfNewer,
                to: destination, password: password,
                progress: progress, outcome: &outcome)
            return outcome
        } onProgress: {
            onProgress?($0)
        }
    }
}
