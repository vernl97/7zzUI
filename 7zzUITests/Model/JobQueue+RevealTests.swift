//
//  JobQueue+RevealTests.swift
//  7zzUITests
//
//  Whether a finished job reveals its result in Finder: beside placements
//  from Finder do not, a different destination does.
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

    // MARK: - Reveal when done

    func testBesidePlacementsDoNotAutoReveal() async throws {
        let archive = try await makeArchive()

        let besideInFolder = try XCTUnwrap(
            queue.enqueue([.extract(archive: archive, placement: .besideInFolder, fromFinder: true)]).first)
        try await finish(besideInFolder)
        XCTAssertEqual(besideInFolder.state, .finished, besideInFolder.statusLine)
        XCTAssertFalse(besideInFolder.shouldRevealWhenDone)

        let beside = try XCTUnwrap(
            queue.enqueue([.extract(archive: archive, placement: .beside, fromFinder: true)]).first)
        try await finish(beside)
        XCTAssertEqual(beside.state, .finished, beside.statusLine)
        XCTAssertFalse(beside.shouldRevealWhenDone)

        let inApp = try XCTUnwrap(
            queue.enqueue([.extract(archive: archive, placement: .beside, fromFinder: false)]).first)
        try await finish(inApp)
        XCTAssertEqual(inApp.state, .finished, inApp.statusLine)
        XCTAssertTrue(inApp.shouldRevealWhenDone)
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

    // MARK: - Helpers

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
