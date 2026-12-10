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
    private var last = Date.distantPast
    private let interval: TimeInterval = 1.0 / 15

    func allow(_ now: Date = .now) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard now.timeIntervalSince(last) >= interval else { return false }
        last = now
        return true
    }
}
