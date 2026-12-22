//
//  ArchiveBrowser+DraggingOutTests.swift
//  7zzUITests
//
//  Dragging a file or folder out of the browser: what the file promise
//  delivers once the drop lands, checked without a pointer.
//

import SevenZipCore
import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
final class ArchiveBrowserDraggingOutTests: XCTestCase {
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

    // MARK: - Dragging out
    //
    // The drag itself is AppKit and needs a pointer; what a file promise does
    // once the drop lands is this, and this can be checked.

    func testDraggingAFileOutDeliversItsBytesAndUnpacksItOnce() async throws {
        let browser = ArchiveBrowser(
            url: try await make("tree.7z", from: [fixtures.tree]),
            preferences: preferences, queue: queue)
        await browser.open()
        let level = try XCTUnwrap(browser.current)
        let hello = try XCTUnwrap(level.tree.allNodes.first { $0.path == "tree/hello.txt" })

        let sourceDrag = await browser.fileForDrag(hello, from: level.id)
        let source = try XCTUnwrap(sourceDrag)
        XCTAssertTrue(source.path.hasPrefix(browser.scratch.path))
        let dropped = fixtures.path("Desktop").appending(component: hello.name)
        try FileManager.default.createDirectory(
            at: dropped.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try DragOutController.deliver(source, to: dropped)
        XCTAssertEqual(try String(contentsOf: dropped, encoding: .utf8), Fixtures.files["hello.txt"])

        let again = await browser.fileForDrag(hello, from: level.id)
        XCTAssertEqual(again, source, "a second drag reuses the first copy")
        browser.close()
    }

    func testDraggingAFolderOutBringsEverythingInsideIt() async throws {
        let browser = ArchiveBrowser(
            url: try await make("tree.7z", from: [fixtures.tree]),
            preferences: preferences, queue: queue)
        await browser.open()
        let level = try XCTUnwrap(browser.current)
        let tree = try XCTUnwrap(level.tree.allNodes.first { $0.path == "tree" })

        let sourceDrag = await browser.fileForDrag(tree, from: level.id)
        let source = try XCTUnwrap(sourceDrag)
        XCTAssertEqual(source.lastPathComponent, "tree")
        let dropped = fixtures.path("Desktop").appending(component: "tree")
        try FileManager.default.createDirectory(
            at: dropped.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try DragOutController.deliver(source, to: dropped)
        XCTAssertEqual(Fixtures.differences(between: fixtures.tree, and: dropped), [])

        // One level down: the folder alone, not the one it sits in.
        let sub = try XCTUnwrap(level.tree.allNodes.first { $0.path == "tree/sub" })
        let subSourceDrag = await browser.fileForDrag(sub, from: level.id)
        let subSource = try XCTUnwrap(subSourceDrag)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: subSource.path), ["nested.txt"])
        browser.close()
    }

    func testAFolderOnlyImpliedByItsContentsStillArrivesAsAFolder() async throws {
        // Take the folder's own entry out, leaving only the path under it.
        let full = try await Archive.open(try await make("full.7z", from: [fixtures.tree]))
        let folderEntry = try XCTUnwrap(full.entries.first { $0.path == "tree/sub" && $0.isDirectory })
        let implied = fixtures.path("implied.7z")
        try await full.writeDeleting(IndexSet(integer: Int(folderEntry.index)), to: implied)

        let browser = ArchiveBrowser(url: implied, preferences: preferences, queue: queue)
        await browser.open()
        let level = try XCTUnwrap(browser.current)
        let sub = try XCTUnwrap(level.tree.allNodes.first { $0.path == "tree/sub" })
        XCTAssertNil(sub.record, "the folder should exist only in the tree")

        let sourceDrag = await browser.fileForDrag(sub, from: level.id)
        let source = try XCTUnwrap(sourceDrag)
        XCTAssertEqual(source.lastPathComponent, "sub")
        XCTAssertEqual(
            try String(contentsOf: source.appending(component: "nested.txt"), encoding: .utf8),
            Fixtures.files["sub/nested.txt"])
        browser.close()
    }

    func testADragFromBeforeAnEditPromisesNothing() async throws {
        let browser = ArchiveBrowser(
            url: try await make("tree.7z", from: [fixtures.tree]),
            preferences: preferences, queue: queue)
        await browser.open()
        let before = try XCTUnwrap(browser.current)
        let hello = try XCTUnwrap(before.tree.allNodes.first { $0.path == "tree/hello.txt" })
        let blob = try XCTUnwrap(before.tree.allNodes.first { $0.path == "tree/blob.bin" })

        await browser.delete([blob.id])
        XCTAssertNil(browser.problem)
        let stale = await browser.fileForDrag(hello, from: before.id)
        XCTAssertNil(stale)
        XCTAssertNotNil(browser.problem, "the drop should be told why nothing arrived")
        browser.close()
    }

    func testDraggedOutFileInheritsTheArchivesQuarantine() async throws {
        let archive = try await make("tree.7z", from: [fixtures.tree])
        var values = URLResourceValues()
        values.quarantineProperties = [
            "LSQuarantineAgentName": "Safari",
            "LSQuarantineAgentBundleIdentifier": "com.apple.Safari",
            "LSQuarantineType": "LSQuarantineTypeWebDownload",
            "LSQuarantineTimeStamp": Date(timeIntervalSince1970: 1_700_000_000),
            "LSQuarantineEventIdentifier": "11111111-2222-3333-4444-555555555555",
        ]
        var archiveCopy = archive
        try archiveCopy.setResourceValues(values)
        let quarantine = try XCTUnwrap(Quarantine.properties(of: archive))

        let browser = ArchiveBrowser(url: archive, preferences: preferences, queue: queue)
        await browser.open()
        XCTAssertEqual(browser.archiveQuarantine, quarantine)
        let level = try XCTUnwrap(browser.current)
        let hello = try XCTUnwrap(level.tree.allNodes.first { $0.path == "tree/hello.txt" })

        let sourceDrag = await browser.fileForDrag(hello, from: level.id)
        let source = try XCTUnwrap(sourceDrag)
        let dropped = fixtures.path("Desktop").appending(component: hello.name)
        try FileManager.default.createDirectory(
            at: dropped.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try DragOutController.deliver(
            source, to: dropped, quarantine: browser.archiveQuarantine)

        XCTAssertEqual(
            Quarantine.properties(of: dropped)?.raw["LSQuarantineEventIdentifier"] as? String,
            "11111111-2222-3333-4444-555555555555")
        browser.close()
    }

    // MARK: - Helpers

    private func make(_ name: String, from sources: [URL], format: String? = nil) async throws -> URL {
        let url = fixtures.path(name)
        try await Archive.create(at: url, from: sources, format: format)
        return url
    }
}
