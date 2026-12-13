//
//  EngineSignal.swift
//  7zzUITests
//
//  Waiting for a signal that arrives on an engine thread, without blocking
//  the actor that has to notice it.
//

import Foundation

/// A one-shot flag any thread may set and any task may await, and that reports
/// which call was the first.
///
/// `XCTestExpectation` is the wrong tool for a signal raised from the engine's
/// progress callback: the callback can be parallel (LZMA2 reports from several
/// worker threads) and the test that waits is MainActor-isolated, so
/// `await fulfillment(of:)` parks the main thread in `XCTWaiter` while both the
/// callback's delivery and the timeout need that thread. A test that paused the
/// gate in `onProgress` then never resumes it, and the engine sits in
/// `PauseGate.waitIfPaused` until the suite gives up. Polling a flag while the
/// main actor stays free cannot deadlock.
nonisolated final class EngineSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var signalled = false

    /// Sets the flag and reports whether this call was the first one.
    @discardableResult
    func signal() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !signalled else { return false }
        signalled = true
        return true
    }

    var isSignalled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return signalled
    }

    /// Returns `false` if the signal did not arrive within `timeout`.
    @discardableResult
    func wait(timeout: Duration = .seconds(10)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !isSignalled {
            if Task.isCancelled || ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return true
    }
}

/// Thrown when an engine operation outlives its test's patience.
struct DeadlineExceeded: Error, CustomStringConvertible {
    var description: String { "the engine did not finish before the test's deadline" }
}

/// Awaits `task` but fails instead of hanging the suite when it never returns —
/// a gate still paused is the usual reason. The engine only stops at its next
/// checkpoint, so a timeout cancels the task and lets it stop there.
nonisolated func awaiting<T: Sendable>(
    _ task: Task<T, Error>,
    timeout: Duration = .seconds(20)
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask {
            // Cancelling this child must reach the operation itself; awaiting
            // `task.value` alone would ignore it.
            try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        }
        group.addTask {
            try await Task.sleep(for: timeout)
            throw DeadlineExceeded()
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw DeadlineExceeded() }
        return first
    }
}
