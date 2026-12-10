//
//  PauseGate.swift
//  7zzUI
//
//  A gate that pauses and resumes an extraction while the engine runs.
//

import Foundation
@preconcurrency import SevenZipKit

/// A condition gate that lets the UI pause and resume an extraction while
/// the engine is running on its serial queue.
public nonisolated final class PauseGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var paused = false
    private var cancelled = false

    public init() {}

    public var isPaused: Bool {
        condition.lock()
        defer { condition.unlock() }
        return paused
    }

    public func pause() {
        condition.lock()
        paused = true
        condition.unlock()
    }

    public func resume() {
        condition.lock()
        paused = false
        condition.broadcast()
        condition.unlock()
    }

    public func cancel() {
        condition.lock()
        cancelled = true
        paused = false
        condition.broadcast()
        condition.unlock()
    }

    /// Blocks while paused until resumed or cancelled; returns `false` if cancelled.
    func waitIfPaused(isCancelled: () -> Bool) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        while paused && !cancelled && !isCancelled() {
            condition.wait()
        }
        return !cancelled && !isCancelled()
    }
}
