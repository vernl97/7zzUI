//
//  Job+ArchiveRetentionTests.swift
//  7zzUITests
//
//  Finishing or cancelling a job releases the live Archive it was handed,
//  while its row still reads the same from the retained metadata.
//

import XCTest

@testable import _7zzUI

@MainActor
final class JobArchiveRetentionTests: XCTestCase {
    private var fixtures: Fixtures!
    private var preferences: Preferences!
    private var queue: JobQueue!
    private var suiteName: String!
    private var suite: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try Fixtures()
        suiteName = "7zzUITests-\(UUID().uuidString)"
        suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        preferences = Preferences(defaults: suite)
        preferences.revealWhenDone = false
        preferences.offersKeychain = false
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

    func testFinishedSelectionJobReleasesItsArchiveAndKeepsItsMetadata() async throws {
        let archiveURL = try await makeArchive()
        let destination = fixtures.path("out")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let box = WeakArchiveBox()
        var opened: Archive? = try await Archive.open(archiveURL)
        box.value = opened
        let job = try XCTUnwrap(
            queue.enqueue([
                .extractEntries(
                    EntrySelection(
                        archive: opened, archiveName: "picked.7z", indexes: nil,
                        destination: destination, password: nil, title: "picked.7z"))
            ]).first)
        opened = nil
        XCTAssertNotNil(box.value, "a queued job keeps its archive alive")

        try await finish(job)

        XCTAssertEqual(job.state, .finished, job.statusLine)
        XCTAssertNil(box.value, "a finished job must release its Archive")
        XCTAssertEqual(job.title, "picked.7z")
        XCTAssertTrue(job.isExtraction)
        XCTAssertEqual(job.destinationFolder, destination)
        XCTAssertNotNil(job.resultURL)
        guard case .extractEntries(let selection) = job.request else {
            XCTFail("the request must stay a selection")
            return
        }
        XCTAssertNil(selection.archive)
        XCTAssertEqual(selection.archiveName, "picked.7z")
        XCTAssertNil(selection.indexes)
        XCTAssertEqual(selection.destination, destination)
        XCTAssertEqual(selection.title, "picked.7z")
    }

    func testCancellingAQueuedSelectionJobReleasesItsArchive() async throws {
        #if DEBUG
            queue.testOperationRunner = { _ in
                try await Task.sleep(for: .seconds(60))
                throw CancellationError()
            }
            let blocker = try XCTUnwrap(
                queue.enqueue([.extract(archive: fixtures.path("block.7z"))]).first)
            try await waitUntil { blocker.state == .running }

            let archiveURL = try await makeArchive()
            let destination = fixtures.path("out")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let box = WeakArchiveBox()
            var opened: Archive? = try await Archive.open(archiveURL)
            box.value = opened
            let waiting = try XCTUnwrap(
                queue.enqueue([
                    .extractEntries(
                        EntrySelection(
                            archive: opened, archiveName: archiveURL.lastPathComponent, indexes: nil,
                            destination: destination, password: nil, title: "queued"))
                ]).first)
            opened = nil
            XCTAssertEqual(waiting.state, .waiting)
            XCTAssertNotNil(box.value)

            waiting.cancel()
            XCTAssertEqual(waiting.state, .cancelled)
            XCTAssertNil(box.value, "cancelling while queued must release its Archive")
            blocker.cancel()
            try await waitUntil { blocker.isFinished }
            queue.testOperationRunner = nil
        #endif
    }

    func testCancellingARunningSelectionJobReleasesItsArchive() async throws {
        #if DEBUG
            queue.testOperationRunner = { _ in
                try await Task.sleep(for: .seconds(60))
                throw CancellationError()
            }
            let archiveURL = try await makeArchive()
            let destination = fixtures.path("out")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let box = WeakArchiveBox()
            var opened: Archive? = try await Archive.open(archiveURL)
            box.value = opened
            let job = try XCTUnwrap(
                queue.enqueue([
                    .extractEntries(
                        EntrySelection(
                            archive: opened, archiveName: "running.7z", indexes: nil,
                            destination: destination, password: nil, title: "running"))
                ]).first)
            opened = nil
            try await waitUntil { job.state == .running }
            XCTAssertNotNil(box.value, "a running job still needs its archive")

            job.cancel()
            try await waitUntil { job.isFinished }
            XCTAssertEqual(job.state, .cancelled)
            XCTAssertNil(box.value, "a cancelled running job must release its Archive")
            queue.testOperationRunner = nil
        #endif
    }

    func testFailedJobReleasesItsArchive() async throws {
        let archiveURL = try await makeArchive()
        let destination = fixtures.path("out")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let box = WeakArchiveBox()
        var opened: Archive? = try await Archive.open(archiveURL)
        box.value = opened
        let job = Job(
            .extractEntries(
                EntrySelection(
                    archive: opened, archiveName: "broken.7z", indexes: IndexSet(integer: 0),
                    destination: destination, password: nil, title: "broken")))
        opened = nil
        job.begin()
        job.fail(NSError(domain: "test", code: 1))
        XCTAssertEqual(job.state, .failed)
        XCTAssertNil(box.value, "a failed job must release its Archive")
    }

    // MARK: - Helpers

    private func makeArchive() async throws -> URL {
        let url = fixtures.path("tree.7z")
        try await Archive.create(at: url, from: [fixtures.tree])
        return url
    }

    private func finish(_ job: Job, timeout: TimeInterval = 30) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !job.isFinished {
            if Date() > deadline {
                XCTFail("job did not finish")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("condition timed out")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

private final class WeakArchiveBox {
    weak var value: Archive?
}
