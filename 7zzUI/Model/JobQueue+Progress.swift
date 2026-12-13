//
//  JobQueue+Progress.swift
//  7zzUI
//
//  Reporting an operation's progress to its job.
//

import AppKit
import Foundation
import Observation
import SevenZipKit

extension JobQueue {
    // MARK: - Progress

    func progressSink(_ job: Job) -> ProgressObserver {
        let throttle = ProgressThrottle()
        let coalescer = JobProgressCoalescer(job: job)
        // The engine calls back from its own thread. `Job` is main-actor
        // isolated, so all this closure may do with it is hop back — through
        // the coalescer, which keeps at most one drain task per job in flight.
        return { progress in
            guard throttle.allow() else { return }
            coalescer.offer(progress)
        }
    }

    func provider(_ password: String?) -> PasswordProvider? {
        guard let password else { return nil }
        return { password }
    }
}

/// Latest progress for one job, drained on the main actor by a single task.
///
/// Offers only replace `pending` under the lock, so a busy main actor never
/// accumulates one task per engine callback: intermediate values are
/// dropped and the drain records the newest one, then loops if a newer
/// value arrived while it was recording.
private nonisolated final class JobProgressCoalescer: @unchecked Sendable {
    private let lock = NSLock()
    private let job: Job
    private var pending: ArchiveProgress?
    private var drainScheduled = false

    init(job: Job) {
        self.job = job
    }

    func offer(_ progress: ArchiveProgress) {
        lock.lock()
        pending = progress
        guard !drainScheduled else {
            lock.unlock()
            return
        }
        drainScheduled = true
        lock.unlock()

        Task { @MainActor in
            while let next = takePending() {
                job.record(next)
            }
        }
    }

    /// Synchronous, so the lock is never taken in an async context (Swift 6
    /// makes `NSLock` unavailable there). Empty means the drain is over:
    /// clearing the flag under the same lock hands scheduling back to the
    /// next offer.
    private func takePending() -> ArchiveProgress? {
        lock.lock()
        defer { lock.unlock() }
        if let pending {
            self.pending = nil
            return pending
        }
        drainScheduled = false
        return nil
    }
}
