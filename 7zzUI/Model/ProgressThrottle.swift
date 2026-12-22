//
//  ProgressThrottle.swift
//  7zzUI
//
//  Dropping progress callbacks more often than the screen refreshes.
//

import AppKit
import Foundation
import Observation
import SevenZipKit

/// `SetCompleted` fires far more often than a screen refreshes. Dropping the
/// surplus here keeps the main actor out of it entirely.
nonisolated final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var lastUptimeNanoseconds: UInt64 = 0
    private var hasUptimeSample = false
    private let intervalNanoseconds: UInt64 = 66_666_667

    /// The production path: a monotonic clock sampled inside the lock, so
    /// engine callbacks never allocate a `Date` just to be dropped.
    func allow() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = DispatchTime.now().uptimeNanoseconds
        guard !hasUptimeSample || now - lastUptimeNanoseconds >= intervalNanoseconds else { return false }
        hasUptimeSample = true
        lastUptimeNanoseconds = now
        return true
    }
}

/// Latest progress for one operation, drained on the main actor by a single
/// task.
///
/// Offers only replace `pending` under the lock, so a busy main actor never
/// accumulates one task per engine callback: intermediate values are dropped
/// and the drain records the newest one, then loops if a newer value arrived
/// while it was recording.
nonisolated final class ProgressCoalescer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: ArchiveProgress?
    private var drainScheduled = false
    private let deliver: @MainActor @Sendable (ArchiveProgress) -> Void

    init(_ deliver: @escaping @MainActor @Sendable (ArchiveProgress) -> Void) {
        self.deliver = deliver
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

        Task { @MainActor [deliver, self] in
            while let next = takePending() {
                deliver(next)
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
