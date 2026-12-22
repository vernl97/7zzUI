//
//  JobQueue+PausingTests.swift
//  7zzUITests
//
//  Pausing and resuming a running extraction, cancelling one while it is
//  paused, and the rate estimate that must not be dragged down by the pause.
//

import SevenZipCore
import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
final class JobQueuePausingTests: XCTestCase {
    private var fixtures: Fixtures!
    private var preferences: Preferences!
    private var queue: JobQueue!
    private var suiteName: String!
    private var suite: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try Fixtures()
        // A throwaway suite: a test must not rewrite the preferences of
        // whoever is running it.
        suiteName = "7zzUITests-\(UUID().uuidString)"
        suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        preferences = Preferences(defaults: suite)
        // Opening a Finder window per assertion is not a test.
        preferences.revealWhenDone = false
        queue = JobQueue(preferences: preferences)
    }

    override func tearDown() async throws {
        fixtures?.destroy()
        fixtures = nil
        if let suiteName {
            suite?.removePersistentDomain(forName: suiteName)
            UserDefaults.standard.removeSuite(named: suiteName)
        }
        suite = nil
        queue = nil
        try await super.tearDown()
    }

    // MARK: - Pausing

    func testPausingAndResumingAnExtractionJob() async throws {
        let archive = try await makeManyFileArchive(named: "many-pause.7z", fileCount: 600)

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first)
        guard try await waitUntilRunning(job) else { return }
        job.pause()

        XCTAssertEqual(job.state, .paused)
        XCTAssertTrue(job.isPaused)
        XCTAssertTrue(job.canPause)
        XCTAssertTrue(queue.isBusy)
        XCTAssertNil(job.bytesPerSecond)
        XCTAssertNil(job.secondsRemaining)

        // Confirm it stays paused rather than finishing while suspended.
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(job.state, .paused)

        job.resume()
        XCTAssertEqual(job.state, .running)
        try await finish(job)

        XCTAssertEqual(job.state, .finished, job.statusLine)
        let destination = try XCTUnwrap(job.resultURL)
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("payload/file-000.txt").path))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("payload/file-599.txt").path))
    }

    func testCancellingAPausedExtractionJob() async throws {
        let archive = try await makeManyFileArchive(named: "many-cancel.7z", fileCount: 600)

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first)
        try await waitUntilRunning(job)
        job.pause()
        XCTAssertEqual(job.state, .paused)

        job.cancel()
        try await finish(job)

        XCTAssertEqual(job.state, .cancelled)
        XCTAssertFalse(queue.isBusy)
    }

    func testCompressionJobCanPause() throws {
        let output = fixtures.path("out/comp.7z")
        let request = CompressionRequest(
            sources: [fixtures.tree],
            output: output,
            formatName: "7z",
            profile: .fast,
            password: nil,
            encryptsHeader: false)
        let job = Job(.compress(request))
        job.begin()
        XCTAssertTrue(job.isCompression)
        XCTAssertTrue(job.canPause)
        job.pause()
        XCTAssertEqual(job.state, .paused)
        XCTAssertTrue(job.isPaused)
        job.resume()
        XCTAssertEqual(job.state, .running)
    }

    func testPausingAndResumingACompressionJob() async throws {
        let output = fixtures.path("out/paused.7z")
        try FileManager.default.createDirectory(
            at: output.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let request = CompressionRequest(
            sources: [fixtures.tree],
            output: output,
            formatName: "7z",
            profile: .fast,
            password: nil,
            encryptsHeader: false)

        let job = try XCTUnwrap(queue.enqueue([.compress(request)]).first)
        // Every exit path releases the gate: a test that fails while the engine
        // is parked on it would leave the queue blocked for good.
        defer { job.pauseGate.resume() }
        // Hold the gate before the engine's first checkpoint, so even a tiny
        // fixture cannot finish before the test gets to pause it.
        job.pauseGate.pause()
        guard try await waitUntilRunning(job) else { return }
        job.pause()

        XCTAssertEqual(job.state, .paused)
        XCTAssertTrue(job.canPause)
        XCTAssertEqual(job.destinationFolder, output.deletingLastPathComponent())

        // Confirm it stays paused rather than finishing while suspended.
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(job.state, .paused)

        job.resume()
        XCTAssertEqual(job.state, .running)
        try await finish(job)

        XCTAssertEqual(job.state, .finished, job.statusLine)
        let written = try XCTUnwrap(job.resultURL)
        let opened = try await Archive.open(written)
        XCTAssertTrue(opened.entries.contains { $0.path == "tree/hello.txt" })
    }

    func testRateEstimateSuspendIgnoresPauseDuration() {
        var estimate = RateEstimate()
        let t0 = Date(timeIntervalSince1970: 1_000)
        estimate.record(0, at: t0)
        // 1 MB/s over 1 second.
        estimate.record(1_000_000, at: t0.addingTimeInterval(1))
        XCTAssertEqual(estimate.bytesPerSecond ?? 0, 1_000_000, accuracy: 1)

        // Simulate a 60-second pause: suspend() clears lastTime so the gap
        // does not drag the rate down when recording resumes.
        estimate.suspend()
        let tResume = t0.addingTimeInterval(61)
        estimate.record(1_000_000, at: tResume)
        estimate.record(2_000_000, at: tResume.addingTimeInterval(1))
        XCTAssertEqual(estimate.bytesPerSecond ?? 0, 1_000_000, accuracy: 1)
    }

    // MARK: - Quitting

    /// What "Quit Anyway" waits for: stopped jobs, and nothing half-built
    /// left under the archive's name or a temporary one.
    func testCancellingAndWaitingLeavesNoHalfWrittenArchive() async throws {
        // Random, so it takes long enough to be caught in the middle.
        let sources = fixtures.path("large.bin")
        var bytes = Data(count: 96 << 20)
        bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
        try bytes.write(to: sources)
        for replaces in [false, true] {
            let box = fixtures.path("out-\(replaces)")
            try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
            let output = box.appendingPathComponent("new.7z")
            if replaces { try Data("old".utf8).write(to: output) }
            var request = CompressionRequest(
                sources: [sources], output: output, formatName: "7z", profile: .normal, encryptsHeader: false)
            request.replacesExisting = replaces
            let job = try XCTUnwrap(queue.enqueue([.compress(request)]).first)
            guard try await waitUntilRunning(job) else { return }
            while job.completedBytes == 0, !job.isFinished { try await Task.sleep(for: .milliseconds(1)) }

            await queue.cancelAllAndWait()

            XCTAssertFalse(queue.isBusy)
            XCTAssertEqual(job.state, .cancelled, job.statusLine)
            XCTAssertEqual(
                try FileManager.default.contentsOfDirectory(atPath: box.path), replaces ? ["new.7z"] : [])
        }
    }

    // MARK: - Helpers

    private func makeManyFileArchive(named name: String, fileCount: Int) async throws -> URL {
        let box = fixtures.path("many-\(UUID().uuidString)")
        let folder = box.appendingPathComponent("payload")
        try Fixtures.fill(folder, withFiles: fileCount)
        let archive = box.appendingPathComponent(name)
        try await Archive.create(at: archive, from: [folder], level: .store)
        return archive
    }

    /// Waits for `job` to leave `.waiting`; false when it never ran (the
    /// failure is already reported) or finished first.
    @discardableResult
    private func waitUntilRunning(_ job: Job, timeout: TimeInterval = 10) async throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while job.state == .waiting {
            if job.isFinished {
                XCTFail("\(job.title) finished before pausing: \(job.statusLine)")
                return false
            }
            if Date() > deadline {
                XCTFail("\(job.title) never started running: \(job.statusLine)")
                return false
            }
            try await Task.sleep(for: .milliseconds(1))
        }
        return true
    }

    /// Waits for the queue to be done with `job`.
    private func finish(_ job: Job, timeout: TimeInterval = 15) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !job.isFinished {
            if Date() > deadline {
                XCTFail("\(job.title) never finished: \(job.statusLine)")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
