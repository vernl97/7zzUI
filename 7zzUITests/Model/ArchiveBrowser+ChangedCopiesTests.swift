//
//  ArchiveBrowser+ChangedCopiesTests.swift
//  7zzUITests
//
//  A copy edited in another app is offered for saving before it is deleted.
//

import XCTest

@testable import _7zzUI

@MainActor
final class ArchiveBrowserChangedCopiesTests: XCTestCase {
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

    func testOnlyAChangedCopyIsOfferedAndOnlyOnce() async throws {
        let suiteName = "7zzUITests-\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { suite.removePersistentDomain(forName: suiteName) }
        let preferences = Preferences(defaults: suite)
        let keeper = Keeper()
        let browser = ArchiveBrowser(
            url: fixtures.path("a.7z"), preferences: preferences,
            queue: JobQueue(preferences: preferences), interaction: keeper)
        let edited = fixtures.path("edited.txt")
        let untouched = fixtures.path("untouched.txt")
        for file in [edited, untouched] {
            try Data("before".utf8).write(to: file)
            browser.rememberOpenedExternally(file)
        }
        XCTAssertTrue(browser.changedCopies.isEmpty)

        try Data("after, and longer".utf8).write(to: edited)
        XCTAssertEqual(browser.changedCopies.map(\.lastPathComponent), ["edited.txt"])
        XCTAssertTrue(ArchiveBrowser.withChangedCopies.contains { $0 === browser })

        await browser.offerChangedCopies()
        await browser.offerChangedCopies()
        XCTAssertEqual(keeper.offers.map { $0.map(\.lastPathComponent) }, [["edited.txt"]])
    }

    func testSavingNeverReplacesAFile() async throws {
        let folder = fixtures.path("saved")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let taken = folder.appending(component: "notes.txt")
        try Data("mine".utf8).write(to: taken)
        let file = fixtures.path("notes.txt")
        try Data("changed".utf8).write(to: file)

        let saved = try await ArchiveBrowser.save([file], into: folder)
        XCTAssertEqual(try String(contentsOf: taken, encoding: .utf8), "mine")
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(saved.first), encoding: .utf8), "changed")
    }
}

@MainActor
private final class Keeper: JobInteraction {
    private(set) var offers: [[URL]] = []

    func askPassword(for archive: URL, incorrect: Bool, offersKeychain: Bool) async -> PasswordAnswer? { nil }
    func askWritableFolder(message: String, suggesting: URL?) async -> URL? { nil }
    func offerToKeep(_ files: [URL], archiveName: String) async { offers.append(files) }
}
