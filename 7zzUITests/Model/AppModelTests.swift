//
//  AppModelTests.swift
//  7zzUITests
//
//  Dropping work on the main window stages it, and opening or extracting
//  archives routes progress windows (and termination) the way the open
//  windows demand.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

/// A drop on the main window starts nothing: it fills the two lists, and
/// each waits for its button.
@MainActor
final class DropStagingTests: XCTestCase {
    func testDroppedArchivesWaitForTheExtractButton() async {
        let model = AppModel()
        let archive = URL(filePath: "/nowhere/site.tgz.aa")
        let document = URL(filePath: "/nowhere/notes.txt")

        await model.acceptDrop([archive, document, archive])

        XCTAssertEqual(model.stagedArchives, [archive], "once each, and only archives")
        XCTAssertEqual(model.stagedItems, [document])
        XCTAssertTrue(model.queue.jobs.isEmpty, "nothing is extracted on the drop")

        model.unstageArchive(archive)
        XCTAssertTrue(model.stagedArchives.isEmpty)
    }
}

@MainActor
final class ExtractionWindowRoutingTests: XCTestCase {
    private var fixtures: Fixtures!
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var model: AppModel!

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try Fixtures()
        suiteName = "ExtractionWindowRoutingTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        let preferences = Preferences(defaults: defaults)
        preferences.revealWhenDone = false
        model = AppModel(preferences: preferences)
        model.hasOtherOpenWindows = { false }
        model.onRequestTerminate = {}
    }

    override func tearDown() async throws {
        model?.queue.cancelAll()
        model = nil
        fixtures?.destroy()
        fixtures = nil
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
        suiteName = nil
        try await super.tearDown()
    }

    func testOpeningArchiveWithExtractPreferenceRequestsProgressWindowOnly() async {
        model.preferences.openAction = .extract
        let archive = URL(filePath: "/nowhere/sample.7z")

        await model.open([archive])

        XCTAssertTrue(model.hasRequestedWindow)
        XCTAssertEqual(model.pendingWindows, [.progress])
        XCTAssertEqual(model.progressJobIDs, model.queue.jobs.map(\.id))
    }

    func testOpeningTextFileWithExtractPreferenceQueuesExtractionDirectly() async {
        model.preferences.openAction = .extract
        let document = URL(filePath: "/nowhere/notes.txt")

        await model.open([document])

        XCTAssertTrue(model.hasRequestedWindow)
        XCTAssertEqual(model.pendingWindows, [.progress])
        XCTAssertNil(model.compressionDraft)
        XCTAssertEqual(model.progressJobIDs.count, 1)
        XCTAssertEqual(model.queue.jobs.count, 1)
    }

    func testExtractWhenMainWindowClosedRequestsProgressWindow() {
        model.setMainWindowOpen(false)
        let archive = URL(filePath: "/nowhere/sample.zip")

        model.extract([archive])

        XCTAssertEqual(model.pendingWindows, [.progress])
        XCTAssertEqual(model.progressJobIDs.count, 1)
    }

    func testExtractStagedInOpenMainWindowDoesNotOpenProgressWindow() {
        model.setMainWindowOpen(true)
        let archive = URL(filePath: "/nowhere/sample.7z")
        model.stageArchives([archive])

        model.extractStaged()

        XCTAssertTrue(model.pendingWindows.isEmpty)
        XCTAssertTrue(model.progressJobIDs.isEmpty)
        XCTAssertEqual(model.queue.jobs.count, 1)
    }

    func testExtractWithExplicitProgressWindowWhenMainWindowOpenRequestsProgressWindow() {
        model.setMainWindowOpen(true)
        let archive = URL(filePath: "/nowhere/sample.7z")

        model.extract([archive], inProgressWindow: true)

        XCTAssertEqual(model.pendingWindows, [.progress])
        XCTAssertEqual(model.progressJobIDs.count, 1)
    }

    func testOpeningArchiveToExtractRequestsTerminationAfterCleanExtraction() async throws {
        let archive = fixtures.path("sample.7z")
        try await Archive.create(at: archive, from: [fixtures.tree])
        model.preferences.openAction = .extract
        var terminateCount = 0
        model.onRequestTerminate = { terminateCount += 1 }

        await model.open([archive])
        while model.queue.isBusy {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(model.queue.jobs.first?.state, .finished)
        XCTAssertEqual(terminateCount, 1)
    }

    func testOpeningArchiveToExtractDoesNotTerminateWhenOtherWindowsAreOpen() async throws {
        let archive = fixtures.path("sample.7z")
        try await Archive.create(at: archive, from: [fixtures.tree])
        model.preferences.openAction = .extract
        model.hasOtherOpenWindows = { true }
        var terminateCount = 0
        model.onRequestTerminate = { terminateCount += 1 }

        await model.open([archive])
        while model.queue.isBusy {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(model.queue.jobs.first?.state, .finished)
        XCTAssertEqual(terminateCount, 0)
    }

    func testOpeningArchiveToExtractDoesNotTerminateOnFailure() async throws {
        model.preferences.openAction = .extract
        var terminateCount = 0
        model.onRequestTerminate = { terminateCount += 1 }

        await model.open([fixtures.path("missing.7z")])
        while model.queue.isBusy {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(model.queue.jobs.first?.state, .failed)
        XCTAssertEqual(terminateCount, 0)
    }

    func testDismissingFailedExtractionTerminatesWhenNoOtherWindowsAreOpen() async throws {
        model.preferences.openAction = .extract
        var terminateCount = 0
        model.onRequestTerminate = { terminateCount += 1 }

        await model.open([fixtures.path("missing.7z")])
        while model.queue.isBusy {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(model.queue.jobs.first?.state, .failed)
        XCTAssertEqual(terminateCount, 0)

        model.dismissProgressJob(try XCTUnwrap(model.queue.jobs.first))
        XCTAssertEqual(terminateCount, 1)
    }

    func testOpeningMainWindowCancelsAutoTermination() async {
        model.preferences.openAction = .extract
        await model.open([URL(filePath: "/nowhere/sample.7z")])
        XCTAssertTrue(model.shouldTerminateAfterProgress)

        model.show(.main)
        XCTAssertFalse(model.shouldTerminateAfterProgress)
    }

    /// Its folder is recorded before a compression starts, and by then the
    /// person may have the next sheet open.
    func testStartingACompressionLeavesANewerSheetOpen() async throws {
        let output = fixtures.path("old.7z")
        let older = await CompressionDraft.make(sources: [fixtures.tree], preferences: model.preferences)
        older.output = output
        let newer = await CompressionDraft.make(sources: [fixtures.tree], preferences: model.preferences)
        model.compressionDraft = newer

        model.startCompression(older)

        XCTAssertTrue(model.compressionDraft === newer)
        XCTAssertEqual(model.queue.jobs.count, 1)
        model.startCompression(newer)
        XCTAssertNil(model.compressionDraft)
        model.queue.cancelAll()
    }

    func testProgressJobsFollowsTrackedIDsAndIgnoresUnknownOnes() {
        let first = Job(.extract(archive: URL(filePath: "/nowhere/first.zip")))
        let second = Job(.extract(archive: URL(filePath: "/nowhere/second.zip")))
        let untracked = Job(.extract(archive: URL(filePath: "/nowhere/third.zip")))
        model.seedProgressPreview([first, second, untracked])

        model.progressJobIDs = [second.id, UUID(), first.id]

        XCTAssertEqual(model.progressJobs.map(\.id), [second.id, first.id])
        model.progressJobIDs = []
        XCTAssertTrue(model.progressJobs.isEmpty)
    }

    func testHasActiveProgressJobsChecksOnlyTrackedUnfinishedJobs() {
        let waiting = Job(.extract(archive: URL(filePath: "/nowhere/waiting.zip")))
        let running = Job(.extract(archive: URL(filePath: "/nowhere/running.zip")))
        let paused = Job(.extract(archive: URL(filePath: "/nowhere/paused.zip")))
        let finished = Job(.extract(archive: URL(filePath: "/nowhere/finished.zip")))
        let failed = Job(.extract(archive: URL(filePath: "/nowhere/failed.zip")))
        running.begin()
        paused.begin()
        paused.pause()
        finished.begin()
        finished.finish(ArchiveOutcome(), at: URL(filePath: "/nowhere/out"))
        failed.begin()
        failed.fail(NSError(domain: NSCocoaErrorDomain, code: 1))
        model.seedProgressPreview([waiting, running, paused, finished, failed])

        for job in [waiting, running, paused] {
            model.progressJobIDs = [job.id]
            XCTAssertTrue(model.hasActiveProgressJobs, "\(job.title) is still active")
        }
        for job in [finished, failed] {
            model.progressJobIDs = [job.id]
            XCTAssertFalse(model.hasActiveProgressJobs, "\(job.title) has finished")
        }
        model.progressJobIDs = [finished.id, UUID()]
        XCTAssertFalse(model.hasActiveProgressJobs)
        model.progressJobIDs = []
        XCTAssertFalse(model.hasActiveProgressJobs)
    }
}
