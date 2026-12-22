//
//  ArchiveBrowser+HistoryTests.swift
//  7zzUITests
//
//  History stays bounded in depth and in the nested archives it keeps alive.
//

import XCTest

@testable import _7zzUI

@MainActor
final class ArchiveBrowserHistoryTests: XCTestCase {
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

    func testHistoryDepthIsCappedAtItsLimit() async throws {
        let browser = ArchiveBrowser(
            url: try await make("tree.zip", from: [fixtures.tree]),
            preferences: preferences, queue: queue)
        await browser.open()
        let tree = try XCTUnwrap(browser.roots.first { $0.name == "tree" })
        for _ in 0..<60 {
            browser.enter(tree)
            browser.goToFolder(nil)
        }
        XCTAssertEqual(browser.backHistory.count, ArchiveBrowser.historyLimit)
        XCTAssertTrue(browser.canGoBackInHistory)
        browser.goBackInHistory()
        XCTAssertNotNil(browser.current)
        browser.close()
    }

    func testHistoryCapsDistinctNestedArchivesKeptAlive() async throws {
        let inner = try await make("inner.tar", from: [fixtures.tree])
        let outer = try await make("outer.tar", from: [inner])
        let browser = ArchiveBrowser(url: outer, preferences: preferences, queue: queue)
        await browser.open()
        XCTAssertEqual(browser.levels.count, 1)
        let node = try XCTUnwrap(browser.roots.first)

        for _ in 0..<(ArchiveBrowser.nestedArchiveHistoryLimit + 5) {
            await browser.descend(into: node)
            XCTAssertEqual(browser.levels.count, 2)
            browser.goUp()
            XCTAssertEqual(browser.levels.count, 1)
        }

        let nested = Set(
            browser.backHistory.flatMap { $0.dropFirst() }.map { ObjectIdentifier($0.archive) })
        XCTAssertLessThanOrEqual(nested.count, ArchiveBrowser.nestedArchiveHistoryLimit)
        XCTAssertEqual(nested.count, ArchiveBrowser.nestedArchiveHistoryLimit)
        XCTAssertFalse(browser.backHistory.isEmpty)
        browser.close()
    }

    // MARK: - Helpers

    private func make(_ name: String, from sources: [URL], format: String? = nil) async throws -> URL {
        let url = fixtures.path(name)
        try await Archive.create(at: url, from: sources, format: format)
        return url
    }
}
