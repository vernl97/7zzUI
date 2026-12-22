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

    // MARK: - Fixtures

    private func makeArchive(name: String, count: Int) throws -> URL {
        let entries = (0..<count).map {
            TarEntry(name: String(format: "f-%03d.txt", $0), data: Data(repeating: 0x61, count: 256))
        }
        let url = fixtures.path("\(name).tar")
        try makeTar(entries).write(to: url)
        return url
    }

    private struct TarEntry {
        let name: String
        let data: Data
    }

    private func makeTar(_ entries: [TarEntry]) -> Data {
        var archive = Data()
        for entry in entries {
            var header = [UInt8](repeating: 0, count: 512)
            let name = Array(entry.name.utf8)
            precondition(name.count < 100)
            header.replaceSubrange(0..<name.count, with: name)
            putOctal(0o644, width: 8, at: 100, in: &header)
            putOctal(0, width: 8, at: 108, in: &header)
            putOctal(0, width: 8, at: 116, in: &header)
            putOctal(entry.data.count, width: 12, at: 124, in: &header)
            putOctal(0, width: 12, at: 136, in: &header)
            for offset in 148..<156 { header[offset] = 0x20 }
            header[156] = 0x30
            let magic = Array("ustar\0".utf8)
            header.replaceSubrange(257..<(257 + magic.count), with: magic)
            header.replaceSubrange(263..<265, with: [0x30, 0x30])
            let checksum = header.reduce(0) { $0 + Int($1) }
            let checksumBytes = Array(String(format: "%06o", checksum).utf8) + [0x00, 0x20]
            header.replaceSubrange(148..<156, with: checksumBytes)

            archive.append(contentsOf: header)
            archive.append(entry.data)
            let remainder = entry.data.count % 512
            if remainder != 0 {
                archive.append(Data(count: 512 - remainder))
            }
        }
        archive.append(Data(count: 1024))
        return archive
    }

    private func putOctal(
        _ value: Int, width: Int, at offset: Int, in header: inout [UInt8]
    ) {
        let text = String(value, radix: 8)
        let padded = String(repeating: "0", count: max(0, width - 1 - text.count)) + text
        let bytes = Array((String(padded.suffix(width - 1)) + "\0").utf8)
        header.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
    }

}

/// Progress arrives on the archive's queue; collect it behind a lock.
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

nonisolated private final class ProgressReports: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ArchiveProgress] = []

    func append(_ progress: ArchiveProgress) {
        lock.withLock { items.append(progress) }
    }

    var all: [ArchiveProgress] { lock.withLock { items } }
}
