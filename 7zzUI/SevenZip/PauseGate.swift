//
//  PauseGate.swift
//  7zzUI
//
//  A gate that pauses and resumes an extraction while the engine runs.
//

import Foundation
@preconcurrency import SevenZipKit
import os

/// A condition gate that lets the UI pause and resume an extraction while
/// the engine is running on its serial queue.
public nonisolated final class PauseGate: @unchecked Sendable {
    private struct State {
        var paused = false
        var cancelled = false
    }

    private let condition = NSCondition()
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    public init() {}

    public var isPaused: Bool {
        state.withLock { $0.paused }
    }

    public func pause() {
        condition.lock()
        state.withLock { $0.paused = true }
        condition.unlock()
    }

    public func resume() {
        condition.lock()
        state.withLock { $0.paused = false }
        condition.broadcast()
        condition.unlock()
    }

    public func cancel() {
        condition.lock()
        state.withLock {
            $0.cancelled = true
            $0.paused = false
        }
        condition.broadcast()
        condition.unlock()
    }

    /// Blocks while paused until resumed or cancelled; returns `false` if cancelled.
    func waitIfPaused(isCancelled: () -> Bool) -> Bool {
        let snapshot = state.withLock { ($0.paused, $0.cancelled) }
        if !snapshot.0 {
            return !snapshot.1 && !isCancelled()
        }
        condition.lock()
        defer { condition.unlock() }
        while true {
            let current = state.withLock { ($0.paused, $0.cancelled) }
            if !current.0 || current.1 || isCancelled() {
                break
            }
            condition.wait()
        }
        let cancelled = state.withLock { $0.cancelled }
        return !cancelled && !isCancelled()
    }
}
