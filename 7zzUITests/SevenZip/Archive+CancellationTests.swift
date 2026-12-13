//
//  Archive+CancellationTests.swift
//  7zzUITests
//
//  Pausing and cancelling an extraction: a paused extraction resumes
//  cleanly and never deadlocks when cancelled.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

final class ArchiveCancellationTests: XCTestCase {
    private var fixtures: Fixtures!

    override func setUpWithError() throws {
        fixtures = try Fixtures()
    }

    override func tearDown() {
        fixtures.destroy()
        fixtures = nil
    }

    // MARK: - Cancellation & Pause

    func testPausingAndResumingAnExtraction() async throws {
        let url = fixtures.path("pause.7z")
        try await Archive.create(at: url, from: [fixtures.tree], format: "7z", level: .store)
        let archive = try await Archive.open(url)
        let destination = fixtures.path("out-pause")

        let gate = PauseGate()
        let paused = expectation(description: "extraction hit first progress and paused")
        paused.assertForOverFulfill = false
        let pauseOnce = PauseOnce()

        let task = Task {
            try await archive.extract(
                to: destination, pauseGate: gate,
                onProgress: { _ in
                    if pauseOnce.tryAcquire() {
                        gate.pause()
                        paused.fulfill()
                    }
                })
        }

        await fulfillment(of: [paused], timeout: 10)
        // Give the engine queue a brief moment to reach the next checkpoint and block,
        // and verify it does not finish while paused.
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(gate.isPaused)

        gate.resume()
        let outcome = try await task.value
        XCTAssertTrue(outcome.entryErrors.isEmpty)
        XCTAssertEqual(
            Fixtures.differences(
                between: fixtures.tree,
                and: destination.appendingPathComponent("tree")), [])
    }

    func testCancellingAPausedExtractionDoesNotDeadlock() async throws {
        let url = fixtures.path("pause-cancel.7z")
        try await Archive.create(at: url, from: [fixtures.tree], format: "7z", level: .store)
        let archive = try await Archive.open(url)

        let gate = PauseGate()
        let paused = expectation(description: "extraction hit first progress and paused")
        paused.assertForOverFulfill = false

        // Resolved here so the task does not capture the non-Sendable test case.
        let destination = fixtures.path("out-pause-cancel")
        let task = Task {
            try await archive.extract(
                to: destination,
                pauseGate: gate,
                onProgress: { _ in
                    gate.pause()
                    paused.fulfill()
                })
        }

        await fulfillment(of: [paused], timeout: 10)
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("a cancelled paused extraction should not succeed")
        } catch {
            XCTAssertTrue(
                error is CancellationError || error.sevenZipCode == .cancelled,
                "got \(error)")
        }
    }

    func testCancellingAnExtractionStopsIt() async throws {
        let url = fixtures.path("cancel.7z")
        try await Archive.create(at: url, from: [fixtures.tree], format: "7z", level: .store)
        let archive = try await Archive.open(url)

        let started = expectation(description: "extraction started")
        // Progress fires once per chunk, so the first one is the signal and
        // the rest are noise.
        started.assertForOverFulfill = false
        // Resolved here so the task does not capture the non-Sendable test case.
        let destination = fixtures.path("out-cancel")
        let task = Task {
            try await archive.extract(
                to: destination,
                onProgress: { _ in
                    started.fulfill()
                })
        }
        await fulfillment(of: [started], timeout: 10)
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("a cancelled extraction should not succeed")
        } catch {
            // Either the engine noticed first or Swift did; both are cancellation.
            XCTAssertTrue(
                error is CancellationError || error.sevenZipCode == .cancelled,
                "got \(error)")
        }
    }
}

nonisolated private final class PauseOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var triggered = false

    func tryAcquire() -> Bool {
        lock.withLock {
            guard !triggered else { return false }
            triggered = true
            return true
        }
    }
}
