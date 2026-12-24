//
//  JobQueue+RevealTests.swift
//  7zzUITests
//
//  Whether a finished job reveals its result in Finder, including extractions
//  that land beside the archive.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
final class JobQueueRevealTests: XCTestCase {
    private var fixtures: Fixtures!
    private var preferences: Preferences!
    private var queue: JobQueue!
    private var suiteName: String!
    private var suite: UserDefaults!
    private var extraSuites: [(name: String, defaults: UserDefaults)] = []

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
        for extra in extraSuites {
            extra.defaults.removePersistentDomain(forName: extra.name)
            UserDefaults.standard.removeSuite(named: extra.name)
        }
        extraSuites.removeAll()
        suite = nil
        queue = nil
        try await super.tearDown()
    }

    // MARK: - Reveal when done

    func testBesidePlacementsAlsoAutoReveal() async throws {
        let archive = try await makeArchive()

        let besideInFolder = try XCTUnwrap(
            queue.enqueue([.extract(archive: archive, placement: .besideInFolder, fromFinder: true)]).first)
        try await finish(besideInFolder)
        XCTAssertEqual(besideInFolder.state, .finished, besideInFolder.statusLine)
        XCTAssertTrue(besideInFolder.shouldRevealWhenDone)

        let beside = try XCTUnwrap(
            queue.enqueue([.extract(archive: archive, placement: .beside, fromFinder: true)]).first)
        try await finish(beside)
        XCTAssertEqual(beside.state, .finished, beside.statusLine)
        XCTAssertTrue(beside.shouldRevealWhenDone)

        let inApp = try XCTUnwrap(
            queue.enqueue([.extract(archive: archive, placement: .beside, fromFinder: false)]).first)
        try await finish(inApp)
        XCTAssertEqual(inApp.state, .finished, inApp.statusLine)
        XCTAssertTrue(inApp.shouldRevealWhenDone)
    }

    func testConditionalOpensDestinationOnlyWhenDifferentFromArchive() async throws {
        let archive = try await makeArchive()
        var opened: [URL] = []
        queue.openDestination = { opened.append($0) }
        preferences.postExtractionAction = .openWhenDifferent

        let beside = try XCTUnwrap(
            queue.enqueue([.extract(archive: archive, placement: .beside, fromFinder: true)]).first)
        try await finish(beside)
        XCTAssertEqual(beside.state, .finished, beside.statusLine)
        XCTAssertTrue(opened.isEmpty, "beside the archive the destination is already the archive's folder")

        let otherFolder = fixtures.path("conditional-dest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: otherFolder, withIntermediateDirectories: true)
        preferences.destinationPolicy = .fixedFolder
        preferences.fixedDestination = otherFolder

        let elsewhere = try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first)
        try await finish(elsewhere)
        XCTAssertEqual(elsewhere.state, .finished, elsewhere.statusLine)
        XCTAssertEqual(opened.map(\.standardizedFileURL), [otherFolder.standardizedFileURL])
    }

    func testDifferentDestinationAutoRevealsExtractedRoot() async throws {
        let archive = try await makeArchive()
        let otherFolder = fixtures.path("other-dest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: otherFolder, withIntermediateDirectories: true)

        preferences.destinationPolicy = .fixedFolder
        preferences.fixedDestination = otherFolder

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive, fromFinder: true)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished, job.statusLine)
        XCTAssertTrue(job.shouldRevealWhenDone)
        XCTAssertEqual(
            job.resultURL?.path(percentEncoded: false),
            otherFolder.appending(component: "tree").path(percentEncoded: false))
    }

    // MARK: - After extracting

    func testDefaultsRevealAndKeepTheArchive() throws {
        let fresh = Preferences(defaults: try makeDefaults())
        XCTAssertEqual(fresh.postExtractionAction, .reveal)
        XCTAssertFalse(fresh.trashesArchiveAfterExtracting)
    }

    func testTheOldSwitchSeedsTheNewChoice() throws {
        // An upgrade that had turned "Show in Finder" off keeps it off; one
        // that never touched it keeps revealing.
        XCTAssertEqual(try makePreferences(revealing: false).postExtractionAction, .nothing)
        XCTAssertEqual(try makePreferences(revealing: true).postExtractionAction, .reveal)
    }

    func testAStoredChoiceWinsOverTheOldSwitch() throws {
        let defaults = try makeDefaults()
        defaults.set(false, forKey: "RevealWhenDone")
        defaults.set(PostExtractionAction.open.rawValue, forKey: "PostExtractionAction")
        XCTAssertEqual(Preferences(defaults: defaults).postExtractionAction, .open)

        defaults.set(PostExtractionAction.openWhenDifferent.rawValue, forKey: "PostExtractionAction")
        XCTAssertEqual(Preferences(defaults: defaults).postExtractionAction, .openWhenDifferent)
    }

    func testRevealWhenDoneBridgesBothWays() {
        preferences.revealWhenDone = false
        XCTAssertEqual(preferences.postExtractionAction, .nothing)
        preferences.revealWhenDone = true
        XCTAssertEqual(preferences.postExtractionAction, .reveal)
        preferences.postExtractionAction = .open
        XCTAssertTrue(preferences.revealWhenDone)
    }

    // MARK: - Trash after extracting

    func testCleanExtractionTrashesTheSourceArchive() async throws {
        preferences.trashesArchiveAfterExtracting = true
        let name = "trash-me-\(UUID().uuidString).7z"
        let archive = try await makeArchive(named: name)

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive, fromFinder: false)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished, job.statusLine)
        XCTAssertTrue(job.outcome?.entryErrors.isEmpty ?? false)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: archive.path(percentEncoded: false)),
            "a clean extraction should have moved the archive to the Trash")
        removeTrashedCopies(of: name)
    }

    func testExtractionWithEntryErrorsKeepsTheSourceArchive() throws {
        preferences.trashesArchiveAfterExtracting = true
        let skipped = NSError(domain: SZKErrorDomain, code: SZKError.Code.unreadable.rawValue)
        // An entry failed: the archive may still hold the only copy of what
        // did not come out, so it stays.
        XCTAssertFalse(
            queue.trashesSourceArchive(after: ArchiveOutcome(files: 9, entryErrors: [skipped]), of: 9))
        XCTAssertTrue(queue.trashesSourceArchive(after: ArchiveOutcome(files: 9), of: 9))
    }

    /// The archive holds the only copy of what "Skip" left out.
    func testExtractionThatSkippedFilesKeepsTheSourceArchive() {
        preferences.trashesArchiveAfterExtracting = true
        preferences.overwritePolicy = .skip
        XCTAssertFalse(queue.trashesSourceArchive(after: ArchiveOutcome(files: 8), of: 9))
        XCTAssertTrue(queue.trashesSourceArchive(after: ArchiveOutcome(files: 9), of: 9))
    }

    func testFailedExtractionKeepsTheSourceArchive() async throws {
        preferences.trashesArchiveAfterExtracting = true
        preferences.destinationPolicy = .fixedFolder
        let destination = fixtures.path("blocked-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        // A dangling link named after the archive's single root makes the
        // folder the engine would create impossible, while `fileExists` (which
        // follows the link) still reports the name as free — so the destination
        // stays the one this test knows.
        try FileManager.default.createSymbolicLink(
            at: destination.appending(component: "tree"),
            withDestinationURL: fixtures.path("gone-\(UUID().uuidString)"))
        preferences.fixedDestination = destination

        let archive = try await makeArchive()
        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive, fromFinder: false)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .failed, job.statusLine)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: archive.path(percentEncoded: false)),
            "an extraction that failed must not take the archive with it")
    }

    // MARK: - Helpers

    private func makeDefaults() throws -> UserDefaults {
        let name = "7zzUITests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        extraSuites.append((name, defaults))
        return defaults
    }

    private func makePreferences(revealing: Bool) throws -> Preferences {
        let defaults = try makeDefaults()
        defaults.set(revealing, forKey: "RevealWhenDone")
        return Preferences(defaults: defaults)
    }

    /// The archive went to the person's own Trash, not into a fixture: clear
    /// out the copies this test made, matched by its unique name.
    private func removeTrashedCopies(of name: String) {
        guard
            let trash = FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first,
            let items = try? FileManager.default.contentsOfDirectory(
                atPath: trash.path(percentEncoded: false))
        else { return }
        let stem = (name as NSString).deletingPathExtension
        for item in items where item.hasPrefix(stem) {
            try? FileManager.default.removeItem(at: trash.appending(component: item))
        }
    }

    private func makeArchive(
        named name: String = "source.7z",
        password: String? = nil,
        encryptsHeader: Bool = false
    ) async throws -> URL {
        let box = fixtures.path("box-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
        let archive = box.appendingPathComponent(name)
        try await Archive.create(
            at: archive,
            from: [fixtures.tree],
            password: password,
            encryptsHeader: encryptsHeader)
        return archive
    }

    /// Waits for the queue to be done with `job`.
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
