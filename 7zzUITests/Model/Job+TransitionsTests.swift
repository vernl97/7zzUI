//
//  Job+TransitionsTests.swift
//  7zzUITests
//
//  Recording progress twice with the same snapshot must not rewrite
//  observable fields, so an unchanged report does not invalidate rows.
//

import Observation
import XCTest

@testable import _7zzUI

@MainActor
final class JobTransitionsTests: XCTestCase {
    private var fixtures: Fixtures!

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try Fixtures()
    }

    override func tearDown() async throws {
        fixtures?.destroy()
        fixtures = nil
        try await super.tearDown()
    }

    func testRecordingIdenticalProgressDoesNotInvalidateObservers() async throws {
        let archiveURL = fixtures.path("progress.7z")
        try await Archive.create(at: archiveURL, from: [fixtures.tree])
        let archive = try await Archive.open(archiveURL)
        let box = ProgressBox()
        let destination = fixtures.path("extracted")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try await archive.extract(to: destination, onProgress: { box.record($0) })
        let snapshot = try XCTUnwrap(box.first, "the extraction reported progress")

        let job = Job(.extract(archive: archiveURL))
        job.begin()
        job.record(snapshot)
        XCTAssertEqual(job.totalBytes, snapshot.totalBytes)
        XCTAssertEqual(job.completedBytes, snapshot.completedBytes)
        XCTAssertEqual(job.currentPath, snapshot.currentPath)

        var changes = 0
        withObservationTracking {
            _ = job.totalBytes
            _ = job.completedBytes
            _ = job.currentPath
            _ = job.archiveBytesRead
            _ = job.archiveSize
            _ = job.bytesPerSecond
            _ = job.secondsRemaining
        } onChange: {
            MainActor.assumeIsolated { changes += 1 }
        }
        job.record(snapshot)
        XCTAssertEqual(changes, 0, "an identical progress report must not invalidate views")
    }
}

private nonisolated final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: ArchiveProgress?

    func record(_ progress: ArchiveProgress) {
        lock.lock()
        if value == nil { value = progress }
        lock.unlock()
    }

    var first: ArchiveProgress? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
