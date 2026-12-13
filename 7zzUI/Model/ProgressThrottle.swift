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
    private var lastDate = Date.distantPast
    private let interval: TimeInterval = 1.0 / 15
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

    /// Test-injectable clock, kept for callers that drive the throttle with
    /// synthetic dates. Its timeline is independent of `allow()` above.
    func allow(_ now: Date) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard now.timeIntervalSince(lastDate) >= interval else { return false }
        lastDate = now
        return true
    }
}
