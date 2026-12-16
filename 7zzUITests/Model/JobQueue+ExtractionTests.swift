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
    private var fixtures: Fixtures!
    private var preferences: Preferences!
    private var interaction: ExtractionStubInteraction!
    private var queue: JobQueue!
    private var suiteName: String!
    private var suite: UserDefaults!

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

    // MARK: - Helpers

    private func path(_ url: URL?) -> String? {
        url.map {
            $0.path(percentEncoded: false).trimmingCharacters(
                in: CharacterSet(charactersIn: "/"))
        }
    }

    private func makeArchive() async throws -> URL {
        let box = fixtures.path("box-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
        let archive = box.appendingPathComponent("source.7z")
        try await Archive.create(at: archive, from: [fixtures.tree])
        return archive
    }

    private func finish(_ job: Job, timeout: TimeInterval = 60) async throws {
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

@MainActor
private final class ExtractionStubInteraction: JobInteraction {
    var passwords: [String] = []
    var folder: URL?

    func askPassword(for archive: URL, incorrect: Bool, offersKeychain: Bool) async -> PasswordAnswer? {
        guard !passwords.isEmpty else { return nil }
        return PasswordAnswer(password: passwords.removeFirst(), remember: false)
    }

    func askWritableFolder(message: String, suggesting: URL?) async -> URL? {
        folder
    }
}
