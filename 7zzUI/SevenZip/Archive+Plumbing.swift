//
//  Archive+Plumbing.swift
//  7zzUI
//
//  Running work on the archive's serial queue, and bridging cancellation onto the engine.
//

import Foundation
@preconcurrency import SevenZipKit

nonisolated extension Archive {
    // MARK: - Plumbing

    func run(
        pauseGate: PauseGate? = nil,
        qos: OperationQoS? = nil,
        _ body: @escaping @Sendable (SZKArchive, SZKProgressHandler?) throws -> SZKOutcome?,
        onProgress: @escaping @Sendable (ArchiveProgress) -> Void
    )
        async throws -> ArchiveOutcome
    {
        try await withTaskCancellationState(pauseGate: pauseGate) { isCancelled in
            try await withCheckedThrowingContinuation { continuation in
                // SZKArchive is not Sendable and does not need to be: this
                // queue is serial, so only one operation touches it at a time.
                nonisolated(unsafe) let archive = self.archive
                queue.async {
                    qos?.applyToCurrentThread()
                    do {
                        let outcome = try body(
                            archive,
                            progressBridge(isCancelled, onProgress, pauseGate: pauseGate, qos: qos))
                        continuation.resume(returning: ArchiveOutcome(outcome ?? SZKOutcome()))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }
}

// MARK: - Bridging Swift cancellation and pause onto the engine's cooperative checks

/// A flag the engine's progress callback can read from whichever thread it is
/// running on. The engine stops at its next checkpoint, which is what makes
/// cancelling an extraction safe rather than abrupt.
nonisolated final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
    }
}

nonisolated func withTaskCancellationState<T: Sendable>(
    pauseGate: PauseGate? = nil,
    _ body: (CancellationFlag) async throws -> T
) async throws -> T {
    let flag = CancellationFlag()
    return try await withTaskCancellationHandler {
        do {
            let result = try await body(flag)
            try Task.checkCancellation()
            return result
        } catch {
            // The engine reports our own cancel request as SZKError.cancelled;
            // to a caller that cancelled its Task it is a CancellationError.
            if flag.isCancelled, error.sevenZipCode == .cancelled {
                throw CancellationError()
            }
            throw error
        }
    } onCancel: {
        flag.cancel()
        pauseGate?.cancel()
    }
}

nonisolated func progressBridge(
    _ flag: CancellationFlag,
    _ observer: (@Sendable (ArchiveProgress) -> Void)?,
    pauseGate: PauseGate? = nil,
    qos: OperationQoS? = nil
)
    -> SZKProgressHandler
{
    { progress in
        qos?.applyToCurrentThread()
        if flag.isCancelled { return false }
        if let pauseGate, !pauseGate.waitIfPaused(isCancelled: { flag.isCancelled }) {
            return false
        }
        observer?(ArchiveProgress(progress))
        return true
    }
}

nonisolated func bridge(_ provider: @escaping PasswordProvider) -> SZKPasswordProvider {
    { provider() }
}
