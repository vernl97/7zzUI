//
//  ArchiveBrowser+ExtractingTests.swift
//  7zzUITests
//
//  Extracting from the browser goes through the job queue — a selection
//  as picked, and a nested archive from the copy already open.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
final class ArchiveBrowserExtractingTests: XCTestCase {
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

    // MARK: - Extracting

    func testExtractingASelectionGoesThroughTheQueue() async throws {
        let browser = ArchiveBrowser(
            url: try await make("tree.7z", from: [fixtures.tree]),
            preferences: preferences, queue: queue)
        await browser.open()
        let tree = try XCTUnwrap(browser.current?.tree)
        let sub = try XCTUnwrap(tree.allNodes.first { $0.path == "tree/sub" })
        let hello = try XCTUnwrap(tree.allNodes.first { $0.path == "tree/hello.txt" })
        browser.selection = [sub.id, hello.id]

        let folder = fixtures.path("picked")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await browser.extract(to: folder)

        let job = try XCTUnwrap(queue.jobs.last)
        XCTAssertEqual(job.title, "2 items from tree.7z")
        try await finish(job)
        XCTAssertEqual(job.state, .finished, job.statusLine)
        XCTAssertTrue(exists(folder.appending(path: "sub/nested.txt")))
        XCTAssertTrue(exists(folder.appending(path: "hello.txt")))
        XCTAssertFalse(exists(folder.appending(path: "blob.bin")), "only what was picked")
        browser.close()
    }

    func testExtractingANestedArchiveUsesTheOpenCopy() async throws {
        // The inner tar has no file of its own to reopen: the job must work
        // from the archive the browser already has open.
        let inner = try await make("inner.tar", from: [fixtures.tree])
        let browser = ArchiveBrowser(
            url: try await make("outer.tar", from: [inner]),
            preferences: preferences, queue: queue)
        await browser.open()
        await browser.descend(into: try XCTUnwrap(browser.roots.first))
        XCTAssertTrue(try XCTUnwrap(browser.current).isInPlace)

        let folder = fixtures.path("all-of-inner")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await browser.extract(to: folder)
        let job = try XCTUnwrap(queue.jobs.last)
        try await finish(job)
        XCTAssertEqual(job.state, .finished, job.statusLine)
        XCTAssertEqual(
            Fixtures.differences(
                between: fixtures.tree,
                and: folder.appending(component: "tree")), [])
        browser.close()
    }

    // MARK: - Helpers

    private func make(_ name: String, from sources: [URL], format: String? = nil) async throws -> URL {
        let url = fixtures.path(name)
        try await Archive.create(at: url, from: sources, format: format)
        return url
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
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
