//
//  Archive+ProgressTests.swift
//  7zzUITests
//
//  Progress snapshots are throttled, but control stays prompt and the final
//  snapshot is always delivered.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

final class ArchiveProgressTests: XCTestCase {
    private var fixtures: Fixtures!

    override func setUpWithError() throws {
        fixtures = try Fixtures()
    }

    override func tearDown() {
        fixtures.destroy()
        fixtures = nil
    }

    func testManyEntryArchiveSendsFewSnapshotsAndDeliversFinal() async throws {
        let entries = (0..<2000).map {
            TarEntry(name: String(format: "f-%05d.txt", $0), data: Data("tiny".utf8))
        }
        let url = fixtures.path("many-progress.tar")
        try makeTar(entries).write(to: url)
        let archive = try await Archive.open(url)
        let reports = ProgressReports()

        let outcome = try await archive.test(onProgress: { reports.append($0) })

        let snapshots = reports.all
        XCTAssertFalse(snapshots.isEmpty)
        XCTAssertLessThan(
            snapshots.count, entries.count / 10,
            "a 2000-entry archive should send few snapshots, not one per entry")
        XCTAssertEqual(outcome.files, UInt64(entries.count))
        let last = try XCTUnwrap(snapshots.last)
        XCTAssertGreaterThan(last.totalBytes, 0)
        XCTAssertEqual(last.completedBytes, last.totalBytes, "the final snapshot must arrive")
    }

    @MainActor
    func testProductionProgressSinkDeliversLastSnapshotImmediatelyAfterPrior() async throws {
        let suiteName = "7zzUITests-\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer {
            suite.removePersistentDomain(forName: suiteName)
            UserDefaults.standard.removeSuite(named: suiteName)
        }
        let queue = JobQueue(preferences: Preferences(defaults: suite))
        let job = Job(.test(archive: fixtures.path("progress-sink.7z")))
        job.begin()
        let sink = queue.progressSink(job)

        let first = ArchiveProgress(
            TestProgress(
                totalBytes: 100, completedBytes: 50,
                archiveBytesRead: 0, archiveSize: 0, currentPath: "first.txt"))
        let last = ArchiveProgress(
            TestProgress(
                totalBytes: 100, completedBytes: 100,
                archiveBytesRead: 0, archiveSize: 0, currentPath: "last.txt"))
        // Both arrive before the coalescer's drain runs: the later snapshot
        // must not be dropped as "too soon" after the first.
        sink(first)
        sink(last)

        let deadline = Date().addingTimeInterval(2)
        while job.completedBytes != last.completedBytes, Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(job.totalBytes, 100)
        XCTAssertEqual(job.completedBytes, 100, "the last snapshot must reach the job")
        XCTAssertEqual(job.currentPath, "last.txt")
    }

    func testPauseIsNoticedBetweenSnapshots() async throws {
        let url = try makeArchive(name: "pause-snapshots", count: 200)
        let archive = try await Archive.open(url)
        let destination = fixtures.path("out-pause-snapshots")
        let gate = PauseGate()
        defer { gate.resume() }
        let firstSnapshot = EngineSignal()
        let finished = EngineSignal()
        let reports = ProgressReports()

        let task = Task {
            defer { finished.signal() }
            return try await archive.extract(
                to: destination, pauseGate: gate,
                onProgress: { progress in
                    reports.append(progress)
                    if firstSnapshot.signal() {
                        gate.pause()
                    }
                })
        }

        let reached = await firstSnapshot.wait()
        XCTAssertTrue(reached, "extraction never reported progress")
        guard reached else {
            task.cancel()
            return
        }
        // The next checkpoint is between snapshots; it must still stop on
        // the pause gate and not finish the extraction.
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(finished.isSignalled, "paused extraction ran to completion")
        XCTAssertEqual(reports.all.count, 1, "no snapshots should fire while paused")

        gate.resume()
        let outcome = try await awaiting(task)
        XCTAssertTrue(outcome.entryErrors.isEmpty)
        let snapshots = reports.all
        XCTAssertGreaterThanOrEqual(snapshots.count, 2)
        let last = try XCTUnwrap(snapshots.last)
        XCTAssertEqual(last.completedBytes, last.totalBytes, "the final snapshot must arrive")
    }

    func testCancelIsNoticedBetweenSnapshots() async throws {
        let url = try makeArchive(name: "cancel-snapshots", count: 200)
        let archive = try await Archive.open(url)
        let destination = fixtures.path("out-cancel-snapshots")
        let gate = PauseGate()
        defer { gate.resume() }
        let firstSnapshot = EngineSignal()
        let reports = ProgressReports()

        let task = Task {
            try await archive.extract(
                to: destination, pauseGate: gate,
                onProgress: { progress in
                    reports.append(progress)
                    if firstSnapshot.signal() {
                        gate.pause()
                    }
                })
        }

        let reached = await firstSnapshot.wait()
        XCTAssertTrue(reached, "extraction never reported progress")
        guard reached else {
            task.cancel()
            return
        }
        task.cancel()
        do {
            _ = try await awaiting(task)
            XCTFail("a cancelled extraction should not succeed")
        } catch {
            XCTAssertTrue(
                error is CancellationError || error.sevenZipCode == .cancelled,
                "got \(error)")
        }
        XCTAssertEqual(reports.all.count, 1, "cancel was noticed without another snapshot")
    }

    /// Reaching the last file of a solid block decodes the ones before it,
    /// silently. One of those may be the damaged one, and must be named.
    func testAFailureInAnEntryNobodyAskedForKeepsItsOwnName() async throws {
        let folder = fixtures.path("solid")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var rng = SystemRandomNumberGenerator()
        // Random, so the engine stores it as it is and it can be found again.
        let contents = (0..<3).map { _ in Data((0..<40_000).map { _ in UInt8.random(in: 0...255, using: &rng) }) }
        let files = try zip(["a.bin", "b.bin", "c.bin"], contents).map { name, data in
            let file = folder.appending(component: name)
            try data.write(to: file)
            return file
        }
        let url = fixtures.path("solid.7z")
        try await Archive.create(at: url, from: files, format: "7z")
        var bytes = try Data(contentsOf: url)
        let place = try XCTUnwrap(bytes.range(of: contents[1].dropFirst(100).prefix(32)))
        bytes[place.lowerBound] ^= 0xFF
        try bytes.write(to: url)

        let archive = try await Archive.open(url)
        let last = try XCTUnwrap(archive.entries.first { $0.path == "c.bin" })
        let report = try await archive.hash([Int(last.index)], methods: ["CRC32"])

        XCTAssertEqual(report.failures.map { $0.userInfo[NSFilePathErrorKey] as? String }, ["b.bin"])
    }

    // MARK: - Fixtures

    private func makeArchive(name: String, count: Int) throws -> URL {
        let entries = (0..<count).map {
            TarEntry(name: String(format: "f-%03d.txt", $0), data: Data(repeating: 0x61, count: 256))
        }
        let url = fixtures.path("\(name).tar")
        try makeTar(entries).write(to: url)
        return url
    }
}

/// A snapshot with chosen figures: the engine makes the real ones.
private nonisolated final class TestProgress: SZKProgress {
    private let _totalBytes: UInt64
    private let _completedBytes: UInt64
    private let _archiveBytesRead: UInt64
    private let _archiveSize: UInt64
    private let _currentPath: String

    init(
        totalBytes: UInt64, completedBytes: UInt64,
        archiveBytesRead: UInt64, archiveSize: UInt64, currentPath: String
    ) {
        _totalBytes = totalBytes
        _completedBytes = completedBytes
        _archiveBytesRead = archiveBytesRead
        _archiveSize = archiveSize
        _currentPath = currentPath
        super.init()
    }

    override var totalBytes: UInt64 { _totalBytes }
    override var completedBytes: UInt64 { _completedBytes }
    override var archiveBytesRead: UInt64 { _archiveBytesRead }
    override var archiveSize: UInt64 { _archiveSize }
    override var currentPath: String { _currentPath }
}

/// Progress arrives on the archive's queue; collect it behind a lock.
nonisolated private final class ProgressReports: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ArchiveProgress] = []

    func append(_ progress: ArchiveProgress) {
        lock.withLock { items.append(progress) }
    }

    var all: [ArchiveProgress] { lock.withLock { items } }
}
