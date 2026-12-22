//
//  ArchiveBrowserTests.swift
//  7zzUITests
//
//  The browser's core promise, as far as it can be checked without a person: open an
//  archive and see its tree, pick entries out of it, look at one, and walk
//  into an archive inside an archive — in place where the container allows
//  it, unpacked where it does not.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
final class ArchiveBrowserTests: XCTestCase {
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

    // MARK: - Engine: the two primitives the browser is built on

    func testASelectionExtractsWithoutTheFoldersItSitsIn() async throws {
        let archive = try await Archive.open(try await make("tree.7z", from: [fixtures.tree]))
        let nested = try XCTUnwrap(archive.entries.first { $0.path == "tree/sub/nested.txt" })

        let flat = fixtures.path("one-file")
        try await archive.extract(
            IndexSet(integer: Int(nested.index)), to: flat,
            relativeToCommonParent: true)
        XCTAssertEqual(
            try String(contentsOf: flat.appending(component: "nested.txt"), encoding: .utf8),
            Fixtures.files["sub/nested.txt"])
        XCTAssertFalse(exists(flat.appending(path: "tree")))

        // A folder keeps its own name, and only loses the ones above it.
        let folder = try XCTUnwrap(archive.entries.first { $0.path == "tree/sub" })
        let withFolder = fixtures.path("one-folder")
        try await archive.extract(
            IndexSet([Int(folder.index), Int(nested.index)]), to: withFolder,
            relativeToCommonParent: true)
        XCTAssertTrue(exists(withFolder.appending(path: "sub/nested.txt")))
    }

    func testATarInsideATarOpensInPlace() async throws {
        let inner = try await make("inner.tar", from: [fixtures.tree])
        let outer = try await make("outer.tar", from: [inner])

        let archive = try await Archive.open(outer)
        let entry = try XCTUnwrap(archive.entries.first { $0.path == "inner.tar" })
        let nested = try await archive.openEntry(Int(entry.index))
        XCTAssertEqual(nested.formatName, "tar")
        XCTAssertEqual(nested.pathInParent, "inner.tar")
        XCTAssertTrue(nested.entries.contains { $0.path == "tree/hello.txt" })

        // And it extracts, reading through the outer archive's stream.
        let destination = fixtures.path("from-nested")
        let outcome = try await nested.extract(to: destination)
        XCTAssertTrue(outcome.entryErrors.isEmpty, "\(outcome.entryErrors)")
        XCTAssertEqual(
            Fixtures.differences(
                between: fixtures.tree,
                and: destination.appending(component: "tree")), [])
    }

    func testACompressedContainerCannotOpenAnEntryInPlace() async throws {
        let inner = try await make("inner.zip", from: [fixtures.tree])
        let archive = try await Archive.open(try await make("outer.7z", from: [inner]))
        do {
            _ = try await archive.openEntry(0)
            XCTFail("7z compresses its entries; there is no stream to seek in")
        } catch {
            XCTAssertEqual(error.sevenZipCode, .unsupported)
        }
    }

    // MARK: - The browser

    func testATarGzOpensStraightToTheTarInside() async throws {
        let tar = try await make("tree.tar", from: [fixtures.tree])
        let tarGz = try await make("tree.tar.gz", from: [tar], format: "gzip")

        let browser = ArchiveBrowser(url: tarGz, preferences: preferences, queue: queue)
        await browser.open()
        XCTAssertEqual(browser.phase, .ready)
        XCTAssertEqual(browser.levels.map(\.archive.formatName), ["gzip", "tar"])
        XCTAssertEqual(browser.roots.map(\.name), ["tree"])
        XCTAssertFalse(try XCTUnwrap(browser.current).isInPlace, "a gzip stream cannot be seeked into")

        browser.goUp()
        XCTAssertEqual(browser.levels.count, 1)
        XCTAssertEqual(browser.roots.map(\.name), ["tree.tar"])
        browser.close()
    }

    func testBackAndForwardRetraceWhereTheWindowWent() async throws {
        let zip = try await make("inner.zip", from: [fixtures.tree])
        let browser = ArchiveBrowser(
            url: try await make("outer.7z", from: [zip]),
            preferences: preferences, queue: queue)
        await browser.open()
        XCTAssertFalse(browser.canGoBackInHistory, "opening is not a step back from anything")

        await browser.descend(into: try XCTUnwrap(browser.roots.first))
        let tree = try XCTUnwrap(browser.roots.first(where: \.isDirectory))
        browser.enter(tree)
        XCTAssertEqual(browser.currentFolder?.name, "tree")

        browser.goBackInHistory()
        XCTAssertNil(browser.currentFolder)
        XCTAssertEqual(browser.levels.count, 2)
        browser.goBackInHistory()
        XCTAssertEqual(browser.levels.count, 1)
        XCTAssertFalse(browser.canGoBackInHistory)

        browser.goForwardInHistory()
        browser.goForwardInHistory()
        XCTAssertEqual(browser.levels.count, 2)
        XCTAssertEqual(browser.currentFolder?.name, "tree")
        XCTAssertFalse(browser.canGoForwardInHistory)

        browser.goBackInHistory()
        browser.goUp()
        XCTAssertFalse(browser.canGoForwardInHistory, "going somewhere new drops the way forward")
        browser.close()
    }

    func testAZipInsideA7zIsUnpackedAndOpened() async throws {
        let zip = try await make("inner.zip", from: [fixtures.tree])
        let browser = ArchiveBrowser(
            url: try await make("outer.7z", from: [zip]),
            preferences: preferences, queue: queue)
        await browser.open()
        XCTAssertEqual(browser.levels.count, 1, "a 7z holding a zip is not a wrapper to skip")

        let node = try XCTUnwrap(browser.roots.first)
        XCTAssertTrue(browser.looksLikeArchive(node))
        await browser.descend(into: node)
        XCTAssertNil(browser.problem)
        XCTAssertEqual(browser.levels.map(\.archive.formatName), ["7z", "zip"])
        XCTAssertEqual(browser.roots.map(\.name), ["tree"])

        browser.close()
        XCTAssertFalse(exists(browser.scratch), "closing the window takes its scratch folder with it")
    }

    func testFoldersOpenLikeFinderAndUpComesBackOut() async throws {
        let browser = ArchiveBrowser(
            url: try await make("tree.zip", from: [fixtures.tree]),
            preferences: preferences, queue: queue)
        await browser.open()
        XCTAssertFalse(browser.canGoUp)

        let tree = try XCTUnwrap(browser.roots.first { $0.name == "tree" })
        browser.enter(tree)
        XCTAssertEqual(browser.currentFolder?.path, "tree")
        XCTAssertTrue(browser.roots.contains { $0.name == "hello.txt" })

        let sub = try XCTUnwrap(browser.roots.first { $0.name == "sub" })
        browser.enter(sub)
        XCTAssertEqual(browser.folderTrail.map(\.name), ["tree", "sub"])
        XCTAssertEqual(browser.roots.map(\.name), ["nested.txt"])

        browser.goUp()
        XCTAssertEqual(browser.currentFolder?.path, "tree")
        XCTAssertEqual(browser.selection, [sub.id], "coming out selects the folder you were in")

        browser.goToFolder(nil)
        XCTAssertNil(browser.currentFolder)
        XCTAssertEqual(browser.selection, [tree.id])
        XCTAssertEqual(browser.roots.map(\.name), ["tree"])
        browser.close()
    }

    func testSearchingAndFilteringShowAFlatList() async throws {
        let browser = ArchiveBrowser(
            url: try await make("tree.zip", from: [fixtures.tree]),
            preferences: preferences, queue: queue)
        await browser.open()
        XCTAssertFalse(browser.isShowingMatches)

        browser.searchText = "NESTED"
        await browser.waitForPendingWork()
        XCTAssertEqual(browser.matches.map(\.path), ["tree/sub/nested.txt"])

        browser.searchText = ""
        browser.filter = .documents
        await browser.waitForPendingWork()
        XCTAssertEqual(
            Set(browser.matches.map(\.name)),
            ["hello.txt", "nested.txt", "unicode-é☃.txt"])
        browser.filter = .everything
        XCTAssertTrue(browser.matches.isEmpty)
        await browser.waitForPendingWork()
        browser.close()
    }

    func testLateSearchResultsNeverOverwriteNewerOnes() async throws {
        let browser = ArchiveBrowser(
            url: try await make("tree.zip", from: [fixtures.tree]),
            preferences: preferences, queue: queue)
        await browser.open()

        browser.searchText = "nested"
        browser.searchText = "hello"
        await browser.waitForPendingWork()
        XCTAssertEqual(browser.matches.map(\.name), ["hello.txt"])

        browser.searchText = "NESTED"
        browser.searchText = ""
        await browser.waitForPendingWork()
        XCTAssertTrue(browser.matches.isEmpty)
        browser.close()
    }

    func testChangingSortOrderResortsOffMainAndLaterMatchesIt() async throws {
        let browser = ArchiveBrowser(
            url: try await make("tree.zip", from: [fixtures.tree]),
            preferences: preferences, queue: queue)
        await browser.open()
        let kindOrder = [
            KeyPathComparator(\ArchiveNode.kindDescription, comparator: .localizedStandard, order: .reverse)
        ]
        browser.sortOrder = kindOrder
        await browser.waitForPendingWork()
        XCTAssertEqual(browser.current?.tree.rootOrder, kindOrder)

        browser.searchText = "txt"
        await browser.waitForPendingWork()
        let descriptions = browser.matches.map(\.kindDescription)
        XCTAssertEqual(
            descriptions,
            descriptions.sorted { $0.localizedStandardCompare($1) == .orderedDescending })
        browser.close()
    }

    /// Node ids repeat from tree to tree, so a row left over from the last
    /// tree would make a delete or an extract act on the wrong entry.
    func testMatchesOfAReplacedTreeDisappearAtOnce() async throws {
        let browser = ArchiveBrowser(
            url: try await make("tree.zip", from: [fixtures.tree]),
            preferences: preferences, queue: queue)
        await browser.open()
        browser.searchText = "txt"
        XCTAssertTrue(browser.isSearching)
        await browser.waitForPendingWork()
        XCTAssertFalse(browser.isSearching)
        XCTAssertFalse(browser.matches.isEmpty)

        let archive = try XCTUnwrap(browser.current?.archive)
        let level = await browser.makeLevel(archive, title: "again", password: nil, isInPlace: true)
        browser.push(level)
        XCTAssertTrue(browser.matches.isEmpty)
        await browser.waitForPendingWork()
        XCTAssertFalse(browser.matches.isEmpty)
        XCTAssertTrue(browser.matches.allSatisfy { level.tree.node($0.id) === $0 })
        browser.close()
    }

    /// History copies share their folders: going back while a sort is still
    /// running must not trust the order the copy remembers.
    func testGoingBackDuringASortStillSortsTheSharedFolders() async throws {
        let browser = ArchiveBrowser(
            url: try await make("tree.zip", from: [fixtures.tree]),
            preferences: preferences, queue: queue)
        await browser.open()
        let nameOrder = browser.sortOrder
        let tree = try XCTUnwrap(browser.roots.first { $0.name == "tree" })
        browser.enter(tree)
        let names = browser.roots.map(\.name)
        browser.sortOrder = [
            KeyPathComparator(\ArchiveNode.name, comparator: .localizedStandard, order: .reverse)
        ]
        await browser.waitForPendingWork()
        XCTAssertNotEqual(browser.roots.map(\.name), names)

        browser.sortOrder = nameOrder
        browser.goBackInHistory()
        await browser.waitForPendingWork()
        browser.enter(tree)
        XCTAssertEqual(browser.roots.map(\.name), names)
        browser.close()
    }

    func testRapidSortChangesKeepOnlyTheNewestOrder() async throws {
        let browser = ArchiveBrowser(
            url: try await make("tree.zip", from: [fixtures.tree]),
            preferences: preferences, queue: queue)
        await browser.open()
        let tree = try XCTUnwrap(browser.roots.first { $0.name == "tree" })
        browser.enter(tree)
        let originalOrder = browser.sortOrder
        let originalNames = browser.roots.map(\.name)
        let sizeOrder = [KeyPathComparator(\ArchiveNode.sortSize)]
        let reverseNameOrder = [
            KeyPathComparator(\ArchiveNode.name, comparator: .localizedStandard, order: .reverse)
        ]

        // Changing away and back cancels the abandoned sort before it lands.
        browser.sortOrder = sizeOrder
        browser.sortOrder = originalOrder
        await browser.waitForPendingWork()
        XCTAssertEqual(browser.current?.tree.rootOrder, originalOrder)
        XCTAssertEqual(browser.roots.map(\.name), originalNames)

        // A second change while the first is still settling wins.
        let sortedFiles = browser.roots.filter { !$0.isDirectory }.map(\.name)
            .sorted { $0.localizedStandardCompare($1) == .orderedDescending }
        let expectedReverse = browser.roots.filter(\.isDirectory).map(\.name) + sortedFiles
        browser.sortOrder = sizeOrder
        browser.sortOrder = reverseNameOrder
        await browser.waitForPendingWork()
        XCTAssertEqual(browser.current?.tree.rootOrder, reverseNameOrder)
        XCTAssertEqual(browser.roots.map(\.name), expectedReverse)
        browser.close()
    }

    // MARK: - New folders

    func testANewFolderIsWrittenIntoTheArchive() async throws {
        for format in ["zip", "7z"] {
            let url = try await make("new-folder.\(format)", from: [fixtures.tree])
            let browser = ArchiveBrowser(url: url, preferences: preferences, queue: queue)
            await browser.open()
            XCTAssertEqual(browser.phase, .ready, format)

            let first = await browser.createFolder(in: nil)
            let folder = try XCTUnwrap(first, format)
            XCTAssertEqual(folder.name, "untitled folder", format)
            XCTAssertTrue(folder.isDirectory, format)
            XCTAssertEqual(browser.selection, [folder.id], "the new folder is selected")
            XCTAssertNil(browser.problem, format)

            let second = await browser.createFolder(in: nil)
            XCTAssertEqual(try XCTUnwrap(second, format).name, "untitled folder 2", "the name does not collide")

            // The same name is free in another folder, and that is where it goes.
            let tree = try XCTUnwrap(browser.roots.first { $0.name == "tree" }, format)
            let nestedResult = await browser.createFolder(in: tree)
            let nested = try XCTUnwrap(nestedResult, format)
            XCTAssertEqual(nested.path, "tree/untitled folder", format)
            browser.close()

            // Read afresh from disk: an empty folder is a real entry, not just
            // something the browser remembered.
            let entries = try await Archive.open(url).entries
            let reopened = ArchiveTree(entries: entries)
            XCTAssertNotNil(reopened.folder(at: "untitled folder"), format)
            XCTAssertNotNil(reopened.folder(at: "untitled folder 2"), format)
            XCTAssertNotNil(reopened.folder(at: "tree/untitled folder"), format)
        }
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
}
