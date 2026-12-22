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
        // Every exit path releases the gate: a test that fails while the
        // engine is parked on it would leave the queue blocked for good.
        defer { gate.resume() }
        let paused = EngineSignal()

        let task = Task {
            try await archive.extract(
                to: destination, pauseGate: gate,
                onProgress: { _ in
                    // Progress fires once per chunk: pausing on every one would
                    // re-pause the gate right after the test resumes it.
                    if paused.signal() {
                        gate.pause()
                    }
                })
        }

        let reachedFirstCheckpoint = await paused.wait()
        XCTAssertTrue(reachedFirstCheckpoint, "extraction never reported progress")
        guard reachedFirstCheckpoint else {
            task.cancel()
            return
        }
        // Give the engine queue a brief moment to reach the next checkpoint and block,
        // and verify it does not finish while paused.
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(gate.isPaused)

        gate.resume()
        let outcome = try await awaiting(task)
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
        defer { gate.resume() }
        let paused = EngineSignal()

        // Resolved here so the task does not capture the non-Sendable test case.
        let destination = fixtures.path("out-pause-cancel")
        let task = Task {
            try await archive.extract(
                to: destination,
                pauseGate: gate,
                onProgress: { _ in
                    if paused.signal() {
                        gate.pause()
                    }
                })
        }

        let reachedFirstCheckpoint = await paused.wait()
        XCTAssertTrue(reachedFirstCheckpoint, "extraction never reported progress")
        guard reachedFirstCheckpoint else {
            task.cancel()
            return
        }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()

        do {
            _ = try await awaiting(task)
            XCTFail("a cancelled paused extraction should not succeed")
        } catch {
            XCTAssertTrue(
                error is CancellationError || error.sevenZipCode == .cancelled,
                "got \(error)")
        }
    }

    func testCancellingAnExtractionStopsIt() async throws {
        // Enough files that the cancel lands mid-run rather than after the
        // tiny fixture has already finished.
        let payload = fixtures.path("cancel-payload")
        try Fixtures.fill(payload, withFiles: 600)
        let url = fixtures.path("cancel.7z")
        try await Archive.create(at: url, from: [payload], format: "7z", level: .store)
        let archive = try await Archive.open(url)

        let started = EngineSignal()
        // Resolved here so the task does not capture the non-Sendable test case.
        let destination = fixtures.path("out-cancel")
        let task = Task {
            try await archive.extract(
                to: destination,
                onProgress: { _ in
                    started.signal()
                })
        }
        let reportedProgress = await started.wait()
        XCTAssertTrue(reportedProgress, "extraction never reported progress")
        guard reportedProgress else {
            task.cancel()
            return
        }
        task.cancel()

        do {
            _ = try await awaiting(task)
            XCTFail("a cancelled extraction should not succeed")
        } catch {
            // Either the engine noticed first or Swift did; both are cancellation.
            XCTAssertTrue(
                error is CancellationError || error.sevenZipCode == .cancelled,
                "got \(error)")
        }
    }

    /// Half a file under its real name and date passes for the whole one. It
    /// goes; what was finished stays, and so does a file that was there first.
    func testCancellingDeletesOnlyTheFileItWasWriting() async throws {
        let payload = fixtures.path("partial")
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
        try Data("done".utf8).write(to: payload.appending(component: "a.txt"))
        try Data(count: 64 << 20).write(to: payload.appending(component: "big.bin"))
        let url = fixtures.path("partial.zip")
        try await Archive.create(at: url, from: [payload], format: "zip", level: .store)
        let archive = try await Archive.open(url)

        let destination = fixtures.path("out-partial")
        let folder = destination.appending(component: "partial")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let mine = folder.appending(component: "big.bin")
        try Data("mine".utf8).write(to: mine)

        let gate = PauseGate()
        defer { gate.resume() }
        let halfway = EngineSignal()
        let task = Task {
            try await archive.extract(
                to: destination, overwrite: .autoRename, pauseGate: gate,
                onProgress: { progress in
                    // Past everything but the big file, so inside it. Until
                    // then, wait longer than snapshots are apart: the next
                    // checkpoint then sends one, however fast the disk is.
                    if progress.completedBytes > 4096 {
                        if halfway.signal() { gate.pause() }
                    } else {
                        Thread.sleep(forTimeInterval: 0.08)
                    }
                })
        }
        let reachedTheMiddle = await halfway.wait()
        XCTAssertTrue(reachedTheMiddle, "extraction never got far enough")
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 3,
            "the renamed copy is being written")
        task.cancel()
        _ = try? await awaiting(task)

        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["a.txt", "big.bin"])
        XCTAssertEqual(try Data(contentsOf: mine), Data("mine".utf8))
        XCTAssertEqual(try Data(contentsOf: folder.appending(component: "a.txt")), Data("done".utf8))
    }
}
