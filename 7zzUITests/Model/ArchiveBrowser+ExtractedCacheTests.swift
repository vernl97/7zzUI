//
//  ArchiveBrowser+ExtractedCacheTests.swift
//  7zzUITests
//
//  The previewed-copy cache is bounded by count and bytes, never evicts a
//  copy Quick Look, another app or a drag may still be reading, and counts
//  sizes off the main actor.
//

import XCTest

@testable import _7zzUI

@MainActor
final class ArchiveBrowserExtractedCacheTests: XCTestCase {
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

    func testExtractedCopiesAreCappedByCount() async throws {
        let browser = try await open(extractedLimit: 2, extractedByteLimit: UInt64.max)
        let level = try XCTUnwrap(browser.current)
        let hello = try node(browser, "tree/hello.txt")
        let unicode = try node(browser, "tree/unicode-é☃.txt")
        let nested = try node(browser, "tree/sub/nested.txt")

        let helloURLResult = await browser.extractForViewing(hello, in: level)
        let helloURL = try XCTUnwrap(helloURLResult)
        let unicodeURLResult = await browser.extractForViewing(unicode, in: level)
        let unicodeURL = try XCTUnwrap(unicodeURLResult)
        XCTAssertEqual(browser.extracted.count, 2, "at the limit both copies stay")
        let nestedURLResult = await browser.extractForViewing(nested, in: level)
        let nestedURL = try XCTUnwrap(nestedURLResult)
        XCTAssertEqual(browser.extracted.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: unicodeURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: nestedURL.path))
        try await waitUntil { !FileManager.default.fileExists(atPath: helloURL.path) }
        browser.close()
    }

    func testExtractedCopiesAreCappedByBytesAndKeepTheNewest() async throws {
        let twoFiles = UInt64(
            Fixtures.files["hello.txt"]!.utf8.count + Fixtures.files["unicode-é☃.txt"]!.utf8.count)
        let browser = try await open(extractedLimit: 10, extractedByteLimit: twoFiles)
        let level = try XCTUnwrap(browser.current)
        let hello = try node(browser, "tree/hello.txt")
        let unicode = try node(browser, "tree/unicode-é☃.txt")
        let nested = try node(browser, "tree/sub/nested.txt")

        let helloURLResult = await browser.extractForViewing(hello, in: level)
        let helloURL = try XCTUnwrap(helloURLResult)
        let unicodeURLResult = await browser.extractForViewing(unicode, in: level)
        let unicodeURL = try XCTUnwrap(unicodeURLResult)
        XCTAssertEqual(browser.extracted.count, 2, "exactly at the byte limit both copies stay")
        let nestedURLResult = await browser.extractForViewing(nested, in: level)
        let nestedURL = try XCTUnwrap(nestedURLResult)
        XCTAssertEqual(browser.extracted.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: unicodeURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: nestedURL.path))
        try await waitUntil { !FileManager.default.fileExists(atPath: helloURL.path) }

        let tiny = try await open(extractedLimit: 10, extractedByteLimit: 1)
        let tinyLevel = try XCTUnwrap(tiny.current)
        let tinyHello = try node(tiny, "tree/hello.txt")
        let tinyNested = try node(tiny, "tree/sub/nested.txt")
        let firstResult = await tiny.extractForViewing(tinyHello, in: tinyLevel)
        let first = try XCTUnwrap(firstResult)
        let secondResult = await tiny.extractForViewing(tinyNested, in: tinyLevel)
        let second = try XCTUnwrap(secondResult)
        try await waitUntil { !FileManager.default.fileExists(atPath: first.path) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
        XCTAssertEqual(tiny.extracted.count, 1, "the newest copy is always kept, however big")
        browser.close()
        tiny.close()
    }

    func testPreviewingCopiesAreNeverEvictedWhilePreviewed() async throws {
        let browser = try await open(extractedLimit: 1, extractedByteLimit: UInt64.max)
        let level = try XCTUnwrap(browser.current)
        let hello = try node(browser, "tree/hello.txt")
        let unicode = try node(browser, "tree/unicode-é☃.txt")
        await browser.preview(hello)
        let previewed = try XCTUnwrap(browser.previewURL)
        let otherResult = await browser.extractForViewing(unicode, in: level)
        let other = try XCTUnwrap(otherResult)

        XCTAssertEqual(browser.extracted.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: previewed.path), "Quick Look still holds it")
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))

        browser.previewURL = nil
        browser.previewURLs = []
        browser.evictExtractedIfNeeded()
        try await waitUntil { !FileManager.default.fileExists(atPath: previewed.path) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
        browser.close()
    }

    func testDiscardExtractedKeepsPreviewedCopyButDeletesTheRest() async throws {
        let browser = try await open(extractedLimit: 10, extractedByteLimit: UInt64.max)
        let level = try XCTUnwrap(browser.current)
        let hello = try node(browser, "tree/hello.txt")
        let unicode = try node(browser, "tree/unicode-é☃.txt")
        await browser.preview(hello)
        let previewed = try XCTUnwrap(browser.previewURL)
        let otherResult = await browser.extractForViewing(unicode, in: level)
        let other = try XCTUnwrap(otherResult)

        browser.discardExtracted()
        XCTAssertTrue(browser.extracted.isEmpty)
        XCTAssertTrue(browser.previewURLs.isEmpty)
        try await waitUntil { !FileManager.default.fileExists(atPath: other.path) }
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: previewed.path),
            "Quick Look may still be reading the listed preview")
        browser.close()
    }

    func testEvictionWaitsWhileAReaderIsDragging() async throws {
        let browser = try await open(extractedLimit: 1, extractedByteLimit: UInt64.max)
        let level = try XCTUnwrap(browser.current)
        let hello = try node(browser, "tree/hello.txt")
        let unicode = try node(browser, "tree/unicode-é☃.txt")
        let helloURLResult = await browser.extractForViewing(hello, in: level)
        let helloURL = try XCTUnwrap(helloURLResult)
        XCTAssertTrue(browser.beginReading())
        let unicodeURLResult = await browser.extractForViewing(unicode, in: level)
        let unicodeURL = try XCTUnwrap(unicodeURLResult)
        XCTAssertEqual(browser.extracted.count, 2, "nothing is evicted while a drag is reading")
        XCTAssertTrue(FileManager.default.fileExists(atPath: helloURL.path))

        browser.endReading()
        try await waitUntil { !FileManager.default.fileExists(atPath: helloURL.path) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: unicodeURL.path))
        browser.close()
    }

    func testCopyOpenedInAnotherAppIsNeverDeleted() async throws {
        let browser = try await open(extractedLimit: 1, extractedByteLimit: 1)
        let level = try XCTUnwrap(browser.current)
        let hello = try node(browser, "tree/hello.txt")
        let unicode = try node(browser, "tree/unicode-é☃.txt")
        let helloURLResult = await browser.extractForViewing(hello, in: level)
        let helloURL = try XCTUnwrap(helloURLResult)
        browser.rememberOpenedExternally(helloURL)
        let unicodeURLResult = await browser.extractForViewing(unicode, in: level)
        let unicodeURL = try XCTUnwrap(unicodeURLResult)
        XCTAssertTrue(FileManager.default.fileExists(atPath: helloURL.path))

        browser.discardExtracted()
        try await waitUntil { !FileManager.default.fileExists(atPath: unicodeURL.path) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: helloURL.path))
        browser.close()
    }

    // MARK: - Helpers

    private func open(extractedLimit: Int, extractedByteLimit: UInt64) async throws -> ArchiveBrowser {
        let url = fixtures.path("tree-\(UUID().uuidString).zip")
        try await Archive.create(at: url, from: [fixtures.tree])
        let browser = ArchiveBrowser(
            url: url, preferences: preferences, queue: queue,
            extractedLimit: extractedLimit, extractedByteLimit: extractedByteLimit)
        await browser.open()
        XCTAssertEqual(browser.phase, .ready)
        return browser
    }

    private func node(_ browser: ArchiveBrowser, _ path: String) throws -> ArchiveNode {
        try XCTUnwrap(browser.current?.tree.allNodes.first { $0.path == path }, "no \(path)")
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
