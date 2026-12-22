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
            XCTAssertTrue(result.droppedSteps.isEmpty)
        }
        let droppedSnapshot = try XCTUnwrap(editor.undoSteps.first?.snapshot)
        XCTAssertTrue(FileManager.default.fileExists(atPath: droppedSnapshot.path))

        let fourth = try await editor.apply("Edit 4", write: writeNewArchive)
        XCTAssertEqual(fourth.droppedSteps.map(\.title), ["Edit 1"])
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
        XCTAssertEqual(third.droppedSteps.map(\.title), ["Edit 1"])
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
        XCTAssertEqual(second.droppedSteps.map(\.title), ["Edit 1"])
        XCTAssertEqual(editor.undoSteps.map(\.title), ["Edit 2"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(editor.undoSteps.last?.snapshot).path))
        editor.discardHistory()
    }

    func testADroppedStepLeavesTheUndoMenuAndEverythingElseStays() async throws {
        let (browser, undoManager) = try await openForEditing(maximumSteps: 2)
        // Something else in the window, a text field say, that can be undone.
        let field = NSObject()
        var typingUndone = false
        for index in 0..<3 {
            try await renameHello(in: browser, undoManager)
            if index == 1 {
                undoManager.beginUndoGrouping()
                undoManager.registerUndo(withTarget: field) { _ in typingUndone = true }
                undoManager.endUndoGrouping()
            }
        }
        XCTAssertEqual(browser.editor?.undoSteps.count, 2)
        browser.forgetHistory(of: [])
        XCTAssertTrue(browser.forgottenMenuTargets.isEmpty, "no group is open, so the entry can go")

        undoManager.undo()
        try await waitUntil { browser.editor?.undoSteps.count == 1 }
        XCTAssertFalse(typingUndone)
        undoManager.undo()
        XCTAssertTrue(typingUndone, "what was typed in between keeps its place")
        undoManager.undo()
        try await waitUntil { browser.editor?.undoSteps.isEmpty == true }
        await browser.editChain?.value
        XCTAssertFalse(undoManager.canUndo, "the dropped step must not leave an entry that does nothing")
        XCTAssertTrue(undoManager.canRedo)
        browser.close()
    }

    /// UndoManager cannot remove anything while a group is open. The entry
    /// then stays for now, and choosing it must change nothing.
    func testAnEntryThatCannotGoYetDoesNothing() async throws {
        let (browser, undoManager) = try await openForEditing(maximumSteps: 1)
        try await renameHello(in: browser, undoManager)
        try await renameHello(in: browser, undoManager)
        XCTAssertEqual(browser.forgottenMenuTargets.count, 1)

        undoManager.undo()
        try await waitUntil { browser.editor?.redoSteps.count == 1 }
        await browser.editChain?.value
        XCTAssertTrue(undoManager.canUndo, "the dropped step's entry is still there")
        let chain = browser.editChain
        undoManager.undo()
        await Task.yield()
        XCTAssertEqual(browser.editChain, chain, "and starts no edit")
        XCTAssertEqual(browser.editor?.redoSteps.count, 1)
        XCTAssertNil(browser.problem)
        browser.close()
    }

    // MARK: - Helpers

    private func openForEditing(maximumSteps: Int) async throws -> (ArchiveBrowser, UndoManager) {
        let browser = ArchiveBrowser(
            url: try await makeArchive("tree.zip"), preferences: preferences, queue: queue,
            editorLimits: .init(maximumSteps: maximumSteps, maximumBytes: UInt64.max))
        let undoManager = UndoManager()
        // Groups by event end with the next click or key, and none come while
        // tests run. So the tests open and close them.
        undoManager.groupsByEvent = false
        browser.undoManager = undoManager
        await browser.open()
        XCTAssertEqual(browser.phase, .ready)
        // The browser's reference is weak; the caller holds this one.
        return (browser, undoManager)
    }

    /// One edit, in an undo group that is open throughout.
    private func renameHello(in browser: ArchiveBrowser, _ undoManager: UndoManager) async throws {
        undoManager.beginUndoGrouping()
        defer { undoManager.endUndoGrouping() }
        let nodes = try XCTUnwrap(browser.current?.tree.allNodes)
        let node = try XCTUnwrap(nodes.first { ["tree/hello.txt", "tree/hi.txt"].contains($0.path) })
        await browser.rename(node, to: node.name == "hi.txt" ? "hello.txt" : "hi.txt")
        XCTAssertNil(browser.problem)
    }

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
