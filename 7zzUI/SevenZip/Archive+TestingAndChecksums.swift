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
        threadLimit: Int? = nil,
        password: PasswordProvider? = nil,
        onProgress: ProgressObserver? = nil,
        qos: OperationQoS? = nil
    ) async throws -> HashReport {
        try await withTaskCancellationState { isCancelled in
            try await withCheckedThrowingContinuation { continuation in
                nonisolated(unsafe) let archive = self.archive
                queue.async {
                    qos?.applyToCurrentThread()
                    do {
                        let report = try archive.hashIndexes(
                            selection, methods: methods,
                            threadLimit: ThreadLimit.optionValue(threadLimit),
                            progress: progressBridge(isCancelled, onProgress, qos: qos),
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
        threadLimit: Int? = nil,
        password: PasswordProvider? = nil,
        onProgress: ProgressObserver? = nil,
        qos: OperationQoS? = nil
    ) async throws -> ArchiveOutcome {
        try await run(qos: qos) { archive, progress in
            var outcome: SZKOutcome?
            try archive.test(
                selection,
                threadLimit: ThreadLimit.optionValue(threadLimit),
                progress: progress,
                passwordProvider: password.map(bridge),
                outcome: &outcome)
            return outcome
        } onProgress: {
            onProgress?($0)
        }
    }
}
