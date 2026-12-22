//
//  ArchiveEditor+RetentionTests.swift
//  7zzUITests
//
//  Undo history is capped by depth and by snapshot bytes, always keeping the
//  newest step, deleting dropped snapshots, and keeping the browser's
//  UndoManager in step with what remains.
//

import XCTest

@testable import _7zzUI

@MainActor
final class ArchiveEditorRetentionTests: XCTestCase {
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

    func testDepthCapDropsOldestSnapshotAndKeepsNewestAndRedo() async throws {
        let url = try await makeArchive("tree.7z")
        let scratch = fixtures.path("scratch")
        let editor = ArchiveEditor(
            url: url, scratch: scratch,
            limits: .init(maximumSteps: 3, maximumBytes: UInt64.max))
        for index in 1...3 {
            let result = try await editor.apply("Edit \(index)", write: writeNewArchive)
            XCTAssertEqual(result.droppedSteps, 0)
        }
        let droppedSnapshot = try XCTUnwrap(editor.undoSteps.first?.snapshot)
        XCTAssertTrue(FileManager.default.fileExists(atPath: droppedSnapshot.path))

        let fourth = try await editor.apply("Edit 4", write: writeNewArchive)
        XCTAssertEqual(fourth.droppedSteps, 1)
        XCTAssertEqual(editor.undoSteps.map(\.title), ["Edit 2", "Edit 3", "Edit 4"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: droppedSnapshot.path), "dropped snapshot removed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "the live archive is untouched")
        let reopened = try await Archive.open(url)
        XCTAssertTrue(reopened.entries.contains { $0.path == "tree/hello.txt" })

        let undone = try await editor.undo()
        XCTAssertEqual(undone, "Edit 4", "the newest step is what undo takes")
        XCTAssertEqual(editor.redoSteps.map(\.title), ["Edit 4"], "the redo side is kept")
        let redone = try await editor.redo()
        XCTAssertEqual(redone, "Edit 4")
        XCTAssertEqual(editor.undoSteps.last?.title, "Edit 4")
        editor.discardHistory()
    }

    func testByteCapDropsOlderSnapshotsAtTheLimit() async throws {
        let url = try await makeArchive("tree.7z")
        let fileSize = try fileByteCount(at: url)
        let scratch = fixtures.path("scratch")
        let atLimit = ArchiveEditor(
            url: url, scratch: scratch,
            limits: .init(maximumSteps: 10, maximumBytes: fileSize * 2))
        _ = try await atLimit.apply("Edit 1", write: writeNewArchive)
        _ = try await atLimit.apply("Edit 2", write: writeNewArchive)
        XCTAssertEqual(atLimit.undoSteps.count, 2, "exactly at the byte limit nothing is dropped")
        let oldest = try XCTUnwrap(atLimit.undoSteps.first?.snapshot)
        let third = try await atLimit.apply("Edit 3", write: writeNewArchive)
        XCTAssertEqual(third.droppedSteps, 1)
        XCTAssertEqual(atLimit.undoSteps.count, 2)
        XCTAssertEqual(atLimit.undoSteps.last?.title, "Edit 3")
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldest.path))
        atLimit.discardHistory()
    }

    func testAlwaysKeepsNewestStepHoweverBigItIs() async throws {
        let url = try await makeArchive("tree.7z")
        let scratch = fixtures.path("scratch")
        let editor = ArchiveEditor(
            url: url, scratch: scratch,
            limits: .init(maximumSteps: 10, maximumBytes: 1))
        _ = try await editor.apply("Edit 1", write: writeNewArchive)
        XCTAssertEqual(editor.undoSteps.map(\.title), ["Edit 1"])
        let second = try await editor.apply("Edit 2", write: writeNewArchive)
        XCTAssertEqual(second.droppedSteps, 1)
        XCTAssertEqual(editor.undoSteps.map(\.title), ["Edit 2"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(editor.undoSteps.last?.snapshot).path))
        editor.discardHistory()
    }

    func testDroppedEditorStepLeavesNoNoOpUndoManagerAction() async throws {
        let url = try await makeArchive("tree.zip")
        let browser = ArchiveBrowser(
            url: url, preferences: preferences, queue: queue,
            editorLimits: .init(maximumSteps: 2, maximumBytes: UInt64.max))
        let undoManager = UndoManager()
        browser.undoManager = undoManager
        await browser.open()
        XCTAssertEqual(browser.phase, .ready)

        var name = "tree/hello.txt"
        for index in 0..<3 {
            let node = try XCTUnwrap(browser.current?.tree.allNodes.first { $0.path == name })
            let next = index.isMultiple(of: 2) ? "hi.txt" : "hello.txt"
            await browser.rename(node, to: next)
            XCTAssertNil(browser.problem)
            name = "tree/" + next
        }
        XCTAssertEqual(browser.editor?.undoSteps.count, 2)

        for remaining in [1, 0] {
            undoManager.undo()
            try await waitUntil { browser.editor?.undoSteps.count == remaining }
        }
        if let chain = browser.editChain { await chain.value }
        // One more undo must not be offered by the menu: the dropped step's
        // action was removed with it.
        XCTAssertFalse(browser.canUndo)
        XCTAssertFalse(undoManager.canUndo, "the dropped step must not leave a no-op menu item")
        XCTAssertTrue(undoManager.canRedo)
        browser.close()
    }

    // MARK: - Helpers

    private func makeArchive(_ name: String) async throws -> URL {
        let url = fixtures.path(name)
        try await Archive.create(at: url, from: [fixtures.tree])
        return url
    }

    private func writeNewArchive(at destination: URL) async throws -> ArchiveOutcome {
        try await Archive.create(at: destination, from: [fixtures.tree], format: "7z")
    }

    private func fileByteCount(at url: URL) throws -> UInt64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.size] as? NSNumber)?.uint64Value ?? 0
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
