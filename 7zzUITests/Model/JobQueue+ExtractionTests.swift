//
//  JobQueue+ExtractionTests.swift
//  7zzUITests
//
//  Queue-level wiring for "Always extract in a subfolder".
//

import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
final class JobQueueExtractionTests: XCTestCase {
    var fixtures: Fixtures!
    var preferences: Preferences!
    var interaction: ExtractionStubInteraction!
    var queue: JobQueue!
    var suiteName: String!
    var suite: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try Fixtures()
        suiteName = "JobQueueExtractionTests-\(UUID().uuidString)"
        suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        preferences = Preferences(defaults: suite)
        preferences.revealWhenDone = false
        interaction = ExtractionStubInteraction()
        queue = JobQueue(preferences: preferences)
        queue.interaction = interaction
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

    func testDefaultOffExtractsSingleRootArchiveWithoutWrapper() async throws {
        let archive = try await makeArchive()

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished)
        let destination = try XCTUnwrap(job.resultURL)
        XCTAssertEqual(
            path(destination),
            path(archive.deletingLastPathComponent().appendingPathComponent("tree")))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: archive.deletingLastPathComponent().appendingPathComponent("source").path))
    }

    func testPreferenceOnWrapsSingleRootFolderArchive() async throws {
        let archive = try await makeArchive()
        preferences.alwaysExtractsIntoSubfolder = true

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished)
        let box = archive.deletingLastPathComponent()
        let destination = try XCTUnwrap(job.resultURL)
        XCTAssertEqual(path(destination), path(box.appendingPathComponent("source")))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("tree/hello.txt").path))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("source").path),
            "the wrapper must be created exactly once")
    }

    func testPreferenceOnWrapsExplicitBesidePlacement() async throws {
        let archive = try await makeArchive()
        preferences.alwaysExtractsIntoSubfolder = true

        let job = try XCTUnwrap(
            queue.enqueue([.extract(archive: archive, placement: .beside)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished)
        let box = archive.deletingLastPathComponent()
        XCTAssertEqual(path(job.resultURL), path(box.appendingPathComponent("source")))
        XCTAssertEqual(path(job.destinationFolder), path(box))
    }

    func testBesideInFolderWrapsOnceWhenPreferenceIsOn() async throws {
        let archive = try await makeArchive()
        preferences.alwaysExtractsIntoSubfolder = true

        let job = try XCTUnwrap(
            queue.enqueue([.extract(archive: archive, placement: .besideInFolder)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished)
        let box = archive.deletingLastPathComponent()
        let destination = try XCTUnwrap(job.resultURL)
        XCTAssertEqual(path(destination), path(box.appendingPathComponent("source")))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("tree/hello.txt").path))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("source").path),
            "besideInFolder and the preference must not nest two wrappers")
    }

    func testWholeArchiveEntrySelectionHonorsPreference() async throws {
        let archive = try await makeArchive()
        preferences.alwaysExtractsIntoSubfolder = true
        let opened = try await Archive.open(archive)
        let destination = archive.deletingLastPathComponent()
        let selection = EntrySelection(
            archive: opened,
            archiveName: archive.lastPathComponent,
            indexes: nil,
            destination: destination,
            password: nil,
            title: archive.lastPathComponent)

        let job = try XCTUnwrap(queue.enqueue([.extractEntries(selection)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished)
        XCTAssertEqual(path(job.resultURL), path(destination.appendingPathComponent("source")))
    }

    // MARK: - Trashing the archive

    func testExtractingASplitArchiveTrashesEveryVolume() async throws {
        let box = fixtures.path("split")
        try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
        try await Archive.create(
            at: box.appendingPathComponent("parts.7z"), from: [fixtures.tree], volumeSize: 100 * 1024)
        let first = box.appendingPathComponent("parts.7z.001")
        let volumes = try FileManager.default.contentsOfDirectory(atPath: box.path).sorted()
        XCTAssertGreaterThan(volumes.count, 2)
        preferences.trashesArchiveAfterExtracting = true
        let trashed = TrashedNames()
        queue.trashItem = { trashed.append($0.lastPathComponent) }

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: first)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished, job.statusLine)
        XCTAssertEqual(trashed.sorted(), volumes)
        XCTAssertEqual(trashed.first, "parts.7z.001")
    }

    /// Two jobs done with the same archive at once: the second leaves it to
    /// the first instead of trashing it again.
    func testTwoJobsFinishingTogetherTrashTheArchiveOnce() async throws {
        let archive = try await makeArchive()
        let trashed = TrashedNames()
        let mayFinish = DispatchSemaphore(value: 0)
        queue.trashItem = {
            trashed.append($0.lastPathComponent)
            mayFinish.wait()
        }

        let first = Task { await queue.trashSourceArchiveIfPresent(archive) }
        while trashed.first == nil { try await Task.sleep(for: .milliseconds(5)) }
        await queue.trashSourceArchiveIfPresent(archive)
        mayFinish.signal()
        await first.value

        XCTAssertEqual(trashed.sorted(), [archive.lastPathComponent])
        XCTAssertTrue(queue.trashingArchives.isEmpty)
    }

    /// An archive inside another has no file of its own, but its folder is
    /// still the folder of the file that was opened.
    func testANestedArchiveKnowsWhichFolderItCameFrom() async throws {
        let archive = try await makeArchive()
        let folder = archive.deletingLastPathComponent()
        let job = Job(
            .extractEntries(
                EntrySelection(
                    archive: try await Archive.open(archive), archiveName: "inner.tar", indexes: nil,
                    destination: folder, password: nil, title: "inner.tar", archiveFolder: folder)))

        job.destinationFolder = folder
        XCTAssertFalse(job.destinationIsDifferentFromArchive)
        job.destinationFolder = fixtures.root
        XCTAssertTrue(job.destinationIsDifferentFromArchive)
    }

}

/// Trash calls happen off the main actor; the lock keeps the test recorder safe.
private final class TrashedNames: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []

    func append(_ name: String) {
        lock.lock()
        names.append(name)
        lock.unlock()
    }

    private var snapshot: [String] {
        lock.lock()
        defer { lock.unlock() }
        return names
    }

    var first: String? { snapshot.first }
    func sorted() -> [String] { snapshot.sorted() }
}
