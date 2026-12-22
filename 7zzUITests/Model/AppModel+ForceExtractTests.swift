//
//  AppModel+ForceExtractTests.swift
//  7zzUITests
//
//  Content-aware routing, force-extract from open and the Finder, moving
//  staged items between lists, and launch window ordering.
//

import SevenZipCore
import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
final class ForceExtractRoutingTests: XCTestCase {
    private var fixtures: Fixtures!
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var model: AppModel!

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try Fixtures()
        suiteName = "ForceExtractRoutingTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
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
            UserDefaults.standard.removeSuite(named: suiteName)
        }
        defaults = nil
        suiteName = nil
        try await super.tearDown()
    }

    private func makeRenamedArchive(_ name: String) async throws -> URL {
        let archive = fixtures.path("\(name).7z")
        try await Archive.create(at: archive, from: [fixtures.tree])
        let renamed = fixtures.path("\(name).dat")
        try FileManager.default.moveItem(at: archive, to: renamed)
        return renamed
    }

    private func extractArchives() -> [URL] {
        model.queue.jobs.compactMap { job in
            guard case .extract(let archive, _, _) = job.request else { return nil }
            return archive
        }
    }

    private func waitUntil(
        _ condition: @MainActor () -> Bool
    ) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out waiting for the expected state")
    }

    // MARK: - Content-aware drops

    func testContentDetectedDropStagesRenamedArchiveWhenPreferenceOn() async throws {
        let renamed = try await makeRenamedArchive("renamed")
        model.preferences.detectsArchiveContent = true

        await model.acceptDrop([renamed])

        XCTAssertEqual(model.stagedArchives, [renamed])
        XCTAssertTrue(model.stagedItems.isEmpty)
        XCTAssertTrue(model.queue.jobs.isEmpty)
    }

    func testRenamedArchiveStaysAnItemWhenContentDetectionIsOff() async throws {
        let renamed = try await makeRenamedArchive("renamed")
        model.preferences.detectsArchiveContent = false

        await model.acceptDrop([renamed])

        XCTAssertTrue(model.stagedArchives.isEmpty)
        XCTAssertEqual(model.stagedItems, [renamed])
    }

    func testAcceptExtractsAllContentDetectedArchives() async throws {
        let renamed = try await makeRenamedArchive("accept")
        model.preferences.detectsArchiveContent = true

        await model.accept([renamed])

        XCTAssertEqual(extractArchives(), [renamed])
        XCTAssertNil(model.compressionDraft)
        XCTAssertEqual(model.pendingWindows, [.progress])
    }

    func testAcceptWithMixedContentArchiveAndTextCompressesBoth() async throws {
        let renamed = try await makeRenamedArchive("mixed")
        let text = fixtures.tree.appendingPathComponent("hello.txt")
        model.preferences.detectsArchiveContent = true

        await model.accept([renamed, text])

        XCTAssertEqual(model.compressionDraft?.sources, [renamed, text])
        XCTAssertTrue(model.queue.jobs.isEmpty)
        XCTAssertEqual(model.pendingWindows, [.main])
    }

    // MARK: - Open with the extract preference

    func testExtractPreferenceQueuesTextAndRenamedArchiveWithoutCompressionDraft() async throws {
        model.preferences.openAction = .extract
        let text = fixtures.tree.appendingPathComponent("hello.txt")
        let renamed = try await makeRenamedArchive("open")

        await model.open([text, renamed])

        XCTAssertNil(model.compressionDraft)
        XCTAssertEqual(extractArchives(), [text, renamed])
        for job in model.queue.jobs {
            guard case .extract(_, let placement, let fromFinder) = job.request else {
                return XCTFail("expected extraction, got \(job.request)")
            }
            XCTAssertEqual(placement, .preference)
            XCTAssertTrue(fromFinder)
        }
        XCTAssertEqual(model.pendingWindows, [.progress])
    }

    func testExtractPreferenceOnDirectoryStillCreatesCompressionDraft() async throws {
        model.preferences.openAction = .extract

        await model.open([fixtures.tree])

        XCTAssertNil(model.queue.jobs.first)
        XCTAssertEqual(model.compressionDraft?.sources, [fixtures.tree])
        XCTAssertEqual(model.pendingWindows, [.main])
    }

    func testExtractPreferenceWithMixedFileAndDirectoryExtractsAndCompresses() async throws {
        model.preferences.openAction = .extract
        let text = fixtures.tree.appendingPathComponent("hello.txt")

        await model.open([fixtures.tree, text])

        XCTAssertEqual(model.compressionDraft?.sources, [fixtures.tree])
        XCTAssertEqual(extractArchives(), [text])
        XCTAssertEqual(model.pendingWindows, [.progress, .main])
    }

    // MARK: - Finder force-extract

    func testFinderForceExtractQueuesArbitraryTextFile() async throws {
        let text = fixtures.tree.appendingPathComponent("hello.txt")
        let request = FinderHandoff(action: .forceExtract, urls: [text])

        await model.perform(request)

        XCTAssertNil(model.compressionDraft)
        XCTAssertEqual(extractArchives(), [text])
        XCTAssertEqual(model.progressJobIDs, model.queue.jobs.map(\.id))
        guard case .extract(_, let placement, let fromFinder) = try XCTUnwrap(model.queue.jobs.first?.request)
        else {
            return XCTFail("expected a force-extraction job")
        }
        XCTAssertEqual(placement, .preference)
        XCTAssertTrue(fromFinder)
    }

    // MARK: - Moving staged items

    func testMoveToExtractRemovesFromItemsAndAddsOnceToArchives() {
        let a = URL(filePath: "/nowhere/a.7z")
        let b = URL(filePath: "/nowhere/b.zip")
        let c = URL(filePath: "/nowhere/c.txt")
        model.stage([a, b, c])

        model.moveToExtract([b, a, b])

        XCTAssertEqual(model.stagedItems, [c])
        XCTAssertEqual(model.stagedArchives, [b, a])

        model.moveToExtract([a, b])
        XCTAssertEqual(model.stagedItems, [c])
        XCTAssertEqual(model.stagedArchives, [b, a])
    }

    // MARK: - Launch window ordering

    func testLaunchOpenMarksWindowRequestedBeforeRoutingAndPreservesPendingWindow() async throws {
        let renamed = try await makeRenamedArchive("launch")
        model.preferences.openAction = .browse
        model.preferences.detectsArchiveContent = true

        model.openFromFinder([renamed])

        XCTAssertTrue(model.hasRequestedWindow)
        if !model.hasRequestedWindow { model.show(.main) }
        XCTAssertTrue(model.pendingWindows.isEmpty, "didFinishLaunching must not add the main window")
        try await waitUntil { !self.model.pendingWindows.isEmpty }
        guard case .browser(let target) = model.pendingWindows.first else {
            return XCTFail("expected a browser window, got \(model.pendingWindows)")
        }
        XCTAssertEqual(target.url, renamed)
        XCTAssertEqual(model.pendingWindows.count, 1)
    }

    func testLaunchExtractionInClosedWindowRequestsProgressAndTerminates() async throws {
        model.preferences.openAction = .extract
        let archive = fixtures.path("launch.7z")
        try await Archive.create(at: archive, from: [fixtures.tree])
        var terminateCount = 0
        model.onRequestTerminate = { terminateCount += 1 }

        model.openFromFinder([archive])

        XCTAssertTrue(model.hasRequestedWindow)
        try await waitUntil { self.model.pendingWindows == [.progress] }
        try await waitUntil { terminateCount == 1 }
        XCTAssertEqual(model.queue.jobs.first?.state, .finished)
        XCTAssertEqual(model.pendingWindows, [.progress])
    }
}
