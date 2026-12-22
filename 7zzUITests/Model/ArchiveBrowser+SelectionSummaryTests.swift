//
//  ArchiveBrowser+SelectionSummaryTests.swift
//  7zzUITests
//
//  The browser caches the selection summary and extract tooltip, and must
//  refresh both on selection, level, edit and undo changes.
//

import SevenZipCore
import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
final class ArchiveBrowserSelectionSummaryTests: XCTestCase {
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

    func testSelectionCacheUpdatesWithTheSelection() async throws {
        let browser = try await open(try await make("tree.7z", from: [fixtures.tree]))
        let tree = try XCTUnwrap(browser.current?.tree)
        let sub = try XCTUnwrap(tree.allNodes.first { $0.path == "tree/sub" })
        let hello = try XCTUnwrap(tree.allNodes.first { $0.path == "tree/hello.txt" })

        XCTAssertEqual(browser.selectionSummary.files, 0)
        XCTAssertEqual(browser.selectionSummary.bytes, 0)
        XCTAssertEqual(browser.extractionSummary, "Everything in “tree.7z”")

        browser.selection = [sub.id]
        let expected = tree.summary(of: [sub.id])
        XCTAssertEqual(browser.selectionSummary.files, expected.files)
        XCTAssertEqual(browser.selectionSummary.bytes, expected.bytes)
        XCTAssertEqual(
            browser.extractionSummary,
            "\(Display.count(UInt64(expected.files), .file)), \(Display.bytes(expected.bytes))")

        browser.selection = [sub.id, hello.id]
        let combined = tree.summary(of: [sub.id, hello.id])
        XCTAssertEqual(browser.selectionSummary.files, combined.files)
        XCTAssertEqual(browser.selectionSummary.bytes, combined.bytes)
        XCTAssertEqual(
            browser.extractionSummary,
            "\(Display.count(UInt64(combined.files), .file)), \(Display.bytes(combined.bytes))")

        browser.selection = []
        XCTAssertEqual(browser.selectionSummary.files, 0)
        XCTAssertEqual(browser.selectionSummary.bytes, 0)
        XCTAssertEqual(browser.extractionSummary, "Everything in “tree.7z”")
        browser.close()
    }

    func testSummaryCacheRefreshesAfterAnEditAndItsUndo() async throws {
        let browser = try await open(try await make("tree.zip", from: [fixtures.tree]))
        let tree = try XCTUnwrap(browser.current?.tree)
        let root = try XCTUnwrap(tree.allNodes.first { $0.path == "tree" })
        let sub = try XCTUnwrap(tree.allNodes.first { $0.path == "tree/sub" })
        let hello = try XCTUnwrap(tree.allNodes.first { $0.path == "tree/hello.txt" })

        browser.selection = [sub.id]
        let beforeEdit = tree.summary(of: [root.id])

        await browser.delete([hello.id])
        XCTAssertNil(browser.problem)
        XCTAssertEqual(browser.selectionSummary.files, 0, "the edit clears the selection")
        XCTAssertEqual(browser.selectionSummary.bytes, 0)
        XCTAssertEqual(browser.extractionSummary, "Everything in “tree.zip”")

        let editedTree = try XCTUnwrap(browser.current?.tree)
        let editedRoot = try XCTUnwrap(editedTree.allNodes.first { $0.path == "tree" })
        browser.selection = [editedRoot.id]
        let afterEdit = editedTree.summary(of: [editedRoot.id])
        XCTAssertEqual(browser.selectionSummary.files, afterEdit.files)
        XCTAssertEqual(browser.selectionSummary.bytes, afterEdit.bytes)
        XCTAssertEqual(afterEdit.files, beforeEdit.files - 1)
        XCTAssertEqual(
            browser.extractionSummary,
            "\(Display.count(UInt64(afterEdit.files), .file)), \(Display.bytes(afterEdit.bytes))")

        await browser.undo()
        XCTAssertNil(browser.problem)
        XCTAssertEqual(browser.selectionSummary.files, 0, "undo clears the selection")
        XCTAssertEqual(browser.selectionSummary.bytes, 0)
        XCTAssertEqual(browser.extractionSummary, "Everything in “tree.zip”")

        let undoneTree = try XCTUnwrap(browser.current?.tree)
        let undoneRoot = try XCTUnwrap(undoneTree.allNodes.first { $0.path == "tree" })
        browser.selection = [undoneRoot.id]
        let afterUndo = undoneTree.summary(of: [undoneRoot.id])
        XCTAssertEqual(browser.selectionSummary.files, afterUndo.files)
        XCTAssertEqual(browser.selectionSummary.bytes, afterUndo.bytes)
        XCTAssertEqual(afterUndo.files, beforeEdit.files)
        XCTAssertEqual(afterUndo.bytes, beforeEdit.bytes)
        browser.close()
    }

    func testSummaryCacheRefreshesOnALevelChange() async throws {
        let tar = try await make("tree.tar", from: [fixtures.tree])
        let tarGz = try await make("tree.tar.gz", from: [tar], format: "gzip")
        let browser = ArchiveBrowser(url: tarGz, preferences: preferences, queue: queue)
        await browser.open()
        XCTAssertEqual(browser.levels.count, 2)
        XCTAssertEqual(browser.extractionSummary, "Everything in “tree.tar”")

        let tree = try XCTUnwrap(browser.current?.tree)
        let root = try XCTUnwrap(tree.allNodes.first { $0.path == "tree" })
        browser.selection = [root.id]
        let expected = tree.summary(of: [root.id])
        XCTAssertEqual(browser.selectionSummary.files, expected.files)
        XCTAssertEqual(browser.selectionSummary.bytes, expected.bytes)

        browser.goUp()
        XCTAssertEqual(browser.levels.count, 1)
        XCTAssertEqual(browser.selectionSummary.files, 0, "the level change clears the selection")
        XCTAssertEqual(browser.selectionSummary.bytes, 0)
        XCTAssertEqual(browser.extractionSummary, "Everything in “tree.tar.gz”")
        browser.close()
    }

    func testTheTreeIsWalkedOncePerChangeAndOnlyWhenAsked() async throws {
        let browser = try await open(try await make("tree.7z", from: [fixtures.tree]))
        let tree = try XCTUnwrap(browser.current?.tree)
        let sub = try XCTUnwrap(tree.allNodes.first { $0.path == "tree/sub" })
        let hello = try XCTUnwrap(tree.allNodes.first { $0.path == "tree/hello.txt" })

        browser.selection = [sub.id, hello.id]
        XCTAssertNil(browser.cachedSelectionSummary, "nothing is worked out until something shows it")
        _ = browser.extractionSummary
        XCTAssertNotNil(browser.cachedSelectionSummary)
        // A value no walk would give: getting it back means there was none.
        browser.cachedSelectionSummary = (files: 77, bytes: 0)
        XCTAssertEqual(browser.selectionSummary.files, 77)
        XCTAssertTrue(browser.extractionSummary.contains("77"), browser.extractionSummary)

        browser.selection = [hello.id]
        XCTAssertEqual(browser.selectionSummary.files, 1)
        browser.close()
    }

    func testWhatShowsTheSummaryIsToldWhenItChanges() async throws {
        let browser = try await open(try await make("tree.7z", from: [fixtures.tree]))
        let hello = try XCTUnwrap(browser.current?.tree.allNodes.first { $0.path == "tree/hello.txt" })
        var changes = 0
        func track() {
            withObservationTracking {
                _ = browser.selectionSummary
            } onChange: {
                MainActor.assumeIsolated { changes += 1 }
            }
        }
        track()
        browser.selection = [hello.id]
        XCTAssertEqual(changes, 1, "from nothing selected")
        track()
        browser.selection = []
        XCTAssertEqual(changes, 2, "from a cached summary")
        browser.close()
    }

    func testAddedFilesGoWhereTheirNameSays() async throws {
        let browser = try await open(try await make("tree.zip", from: [fixtures.tree]))
        let tree = try XCTUnwrap(browser.current?.tree)
        let root = try XCTUnwrap(tree.allNodes.first { $0.path == "tree" })
        let sub = try XCTUnwrap(tree.allNodes.first { $0.path == "tree/sub" })
        let top = String(localized: "the top of the archive")
        XCTAssertNil(browser.addTarget)
        XCTAssertEqual(browser.addTargetName, top)

        browser.enter(root)
        XCTAssertEqual(browser.addTarget?.id, root.id, "nothing selected: the open folder")
        XCTAssertEqual(browser.addTargetName, "“tree”")
        browser.selection = [sub.id]
        XCTAssertEqual(browser.addTargetName, "“sub”")
        browser.close()
    }

    // MARK: - Helpers

    private func open(_ url: URL) async throws -> ArchiveBrowser {
        let browser = ArchiveBrowser(url: url, preferences: preferences, queue: queue)
        await browser.open()
        XCTAssertEqual(browser.phase, .ready)
        return browser
    }

    private func make(_ name: String, from sources: [URL], format: String? = nil) async throws -> URL {
        let url = fixtures.path(name)
        try await Archive.create(at: url, from: sources, format: format)
        return url
    }
}
