//
//  Archive+TestingAndChecksums.swift
//  7zzUI
//
//  Testing an archive, and checksumming its entries without writing anything.
//

import Foundation
@preconcurrency import SevenZipKit

nonisolated extension Archive {
    // MARK: - Testing and checksums
    /// Decodes `selection` (everything when `nil`) and checksums each entry,
    /// writing nothing. Entries that fail to decode are in `failures`.
    public func hash(
        _ selection: IndexSet? = nil, methods: [String],
        password: PasswordProvider? = nil,
        onProgress: ProgressObserver? = nil
    ) async throws -> HashReport {
        try await withTaskCancellationState { isCancelled in
            try await withCheckedThrowingContinuation { continuation in
                nonisolated(unsafe) let archive = self.archive
                queue.async {
                    do {
                        let report = try archive.hashIndexes(
                            selection, methods: methods,
                            progress: progressBridge(isCancelled, onProgress),
                            passwordProvider: password.map(bridge))
                        continuation.resume(returning: HashReport(report))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    /// Decodes and verifies without writing anything.
    @discardableResult
    public func test(
        _ selection: IndexSet? = nil,
        password: PasswordProvider? = nil,
        onProgress: ProgressObserver? = nil
    ) async throws -> ArchiveOutcome {
        try await run { archive, progress in
            var outcome: SZKOutcome?
            try archive.test(
                selection,
                progress: progress,
                passwordProvider: password.map(bridge),
                outcome: &outcome)
            return outcome
        } onProgress: {
            onProgress?($0)
        }
    }
}
