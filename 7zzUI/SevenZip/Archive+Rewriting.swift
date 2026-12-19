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
    //
    // `threadLimit` caps handlers that honour 7-Zip's global `mt` property
    // for any recompression or decoding the rewrite has to do. Formats whose
    // update handler ignores `mt` (such as tar) or has no thread control
    // cannot be capped; unchanged entries and renames are copied as they are.

    /// Writes this archive without the entries in `indexes` to `destination`.
    @discardableResult
    public func writeDeleting(
        _ indexes: IndexSet, to destination: URL, password: String? = nil,
        threadLimit: Int? = nil,
        qos: OperationQoS? = nil,
        onProgress: ProgressObserver? = nil
    ) async throws -> ArchiveOutcome {
        try await run(qos: qos) { archive, progress in
            var outcome: SZKOutcome?
            try archive.writeDeleting(
                indexes, to: destination, password: password,
                threadLimit: ThreadLimit.optionValue(threadLimit),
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
        threadLimit: Int? = nil,
        qos: OperationQoS? = nil,
        onProgress: ProgressObserver? = nil
    ) async throws -> ArchiveOutcome {
        let boxed = Dictionary(uniqueKeysWithValues: newPaths.map { (NSNumber(value: $0.key), $0.value) })
        return try await run(qos: qos) { archive, progress in
            var outcome: SZKOutcome?
            try archive.writeRenaming(
                boxed, to: destination, password: password,
                threadLimit: ThreadLimit.optionValue(threadLimit),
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
        threadLimit: Int? = nil,
        qos: OperationQoS? = nil,
        onProgress: ProgressObserver? = nil
    ) async throws -> ArchiveOutcome {
        try await run(qos: qos) { archive, progress in
            var outcome: SZKOutcome?
            try archive.writeAdding(
                sources, inFolder: folder, onlyIfNewer: onlyIfNewer,
                to: destination, password: password,
                threadLimit: ThreadLimit.optionValue(threadLimit),
                progress: progress, outcome: &outcome)
            return outcome
        } onProgress: {
            onProgress?($0)
        }
    }
}
