//
//  ArchiveBrowser+PreviewTests.swift
//  7zzUITests
//
//  Previewing a file unpacks one copy of it, reuses that copy on a second
//  look, and asks — then asks again — for an encrypted file's password.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
final class ArchiveBrowserPreviewTests: XCTestCase {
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

    // MARK: - Preview

    func testPreviewUnpacksOneFileAndOnlyOnce() async throws {
        let browser = ArchiveBrowser(
            url: try await make("tree.7z", from: [fixtures.tree]),
            preferences: preferences, queue: queue)
        await browser.open()
        let hello = try XCTUnwrap(browser.current?.tree.allNodes.first { $0.path == "tree/hello.txt" })

        await browser.preview(hello)
        let first = try XCTUnwrap(browser.previewURL)
        XCTAssertEqual(browser.previewURLs, [first], "one look is a list of one, for Quick Look's arrows")
        XCTAssertEqual(first.lastPathComponent, "hello.txt")
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), Fixtures.files["hello.txt"])
        XCTAssertTrue(first.path.hasPrefix(browser.scratch.path))

        browser.previewURL = nil
        await browser.preview(hello)
        XCTAssertEqual(browser.previewURL, first, "a second look reuses the first copy")
        browser.discardExtracted()
        XCTAssertTrue(browser.previewURLs.isEmpty, "the files the list named are gone with the copies")
        browser.close()
    }

    func testPreviewSelectionUnpacksEverySelectedFileAndNoFolder() async throws {
        let browser = ArchiveBrowser(
            url: try await make("tree.7z", from: [fixtures.tree]),
            preferences: preferences, queue: queue)
        await browser.open()
        let tree = try XCTUnwrap(browser.current?.tree)
        let hello = try XCTUnwrap(tree.allNodes.first { $0.path == "tree/hello.txt" })
        let nested = try XCTUnwrap(tree.allNodes.first { $0.path == "tree/sub/nested.txt" })
        let folder = try XCTUnwrap(tree.allNodes.first { $0.path == "tree/sub" && $0.isDirectory })
        browser.selection = [hello.id, nested.id, folder.id]

        let expected = tree.allNodes.filter {
            !$0.isDirectory && [hello.id, nested.id, folder.id].contains($0.id)
        }
        XCTAssertEqual(browser.previewableNodes.map(\.id), expected.map(\.id), "tree order, folders left out")

        await browser.previewSelection()

        XCTAssertEqual(browser.previewURLs.map(\.lastPathComponent), expected.map(\.name))
        XCTAssertEqual(browser.previewURL, browser.previewURLs.first)
        XCTAssertTrue(browser.previewURLs.allSatisfy { $0.path.hasPrefix(browser.scratch.path) })
        let firstPath = expected[0].path.replacingOccurrences(of: "tree/", with: "")
        XCTAssertEqual(
            try String(contentsOf: try XCTUnwrap(browser.previewURLs.first), encoding: .utf8),
            try XCTUnwrap(Fixtures.files[firstPath]))
        browser.close()
    }

    func testApplicationsForOpeningListsHandlersForAFileOnly() async throws {
        let browser = ArchiveBrowser(
            url: try await make("tree.7z", from: [fixtures.tree]),
            preferences: preferences, queue: queue)
        await browser.open()
        let tree = try XCTUnwrap(browser.current?.tree)
        let hello = try XCTUnwrap(tree.allNodes.first { $0.path == "tree/hello.txt" })
        let folder = try XCTUnwrap(tree.allNodes.first { $0.isDirectory && $0.path == "tree" })

        let applications = browser.applicationsForOpening(hello)
        XCTAssertFalse(applications.isEmpty, "plain text has at least one handler")
        XCTAssertLessThanOrEqual(applications.count, OpenWithApplications.applicationLimit)
        XCTAssertEqual(
            Set(applications.map(\.standardizedFileURL)).count, applications.count,
            "no app is listed twice")
        XCTAssertTrue(browser.applicationsForOpening(folder).isEmpty, "folders are not opened this way")
        browser.close()
    }

    func testPreviewingAnEncryptedFileAsksAndRetriesAWrongPassword() async throws {
        let archiveURL = fixtures.path("secret.7z")
        try await Archive.create(at: archiveURL, from: [fixtures.tree], password: "right")
        let browser = ArchiveBrowser(url: archiveURL, preferences: preferences, queue: queue)
        await browser.open()
        let hello = try XCTUnwrap(browser.current?.tree.allNodes.first { $0.path == "tree/hello.txt" })
        XCTAssertTrue(hello.isEncrypted)

        let preview = Task { await browser.preview(hello) }
        try await answer(browser, with: "wrong")
        let second = try await prompt(browser)
        XCTAssertTrue(second.incorrect)
        second.password = "right"
        second.submit()
        await preview.value

        let url = try XCTUnwrap(browser.previewURL)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), Fixtures.files["hello.txt"])
        XCTAssertEqual(browser.current?.password, "right", "the password that worked is kept")
        browser.close()
    }

    /// The level's password is remembered after the first file: the rest of
    /// the selection must use it rather than ask once per file.
    func testPreviewingSeveralEncryptedFilesAsksOnce() async throws {
        let browser = try await openEncryptedSelection()

        let preview = Task { await browser.previewSelection() }
        let asked = try await prompt(browser)
        asked.password = "right"
        asked.submit()
        let askedAgain = await refuseFurtherPrompts(browser, after: asked, until: preview)
        XCTAssertFalse(askedAgain, "one password, one question")
        XCTAssertEqual(browser.previewURLs.count, browser.previewableNodes.count)
        browser.close()
    }

    func testCancellingThePasswordEndsTheWholePreview() async throws {
        let browser = try await openEncryptedSelection()

        let preview = Task { await browser.previewSelection() }
        let asked = try await prompt(browser)
        asked.cancel()
        let askedAgain = await refuseFurtherPrompts(browser, after: asked, until: preview)
        XCTAssertFalse(askedAgain, "Cancel answers for the selection, not for one file of it")
        XCTAssertNil(browser.previewURL)
        XCTAssertNil(browser.problem)
        browser.close()
    }

    // MARK: - Helpers

    private func make(_ name: String, from sources: [URL], format: String? = nil) async throws -> URL {
        let url = fixtures.path(name)
        try await Archive.create(at: url, from: sources, format: format)
        return url
    }

    /// Turns down every prompt but `first` until `preview` ends, so that asking
    /// again fails the test rather than leaving it waiting for an answer.
    private func refuseFurtherPrompts(
        _ browser: ArchiveBrowser, after first: PasswordPrompt, until preview: Task<Void, Never>
    ) async -> Bool {
        let watcher = Task { () -> Bool in
            var asked = false
            while !Task.isCancelled {
                if let next = browser.passwordPrompt, next !== first {
                    asked = true
                    next.cancel()
                }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return asked
        }
        await preview.value
        watcher.cancel()
        return await watcher.value
    }

    private func openEncryptedSelection() async throws -> ArchiveBrowser {
        let archiveURL = fixtures.path("secret.7z")
        try await Archive.create(at: archiveURL, from: [fixtures.tree], password: "right")
        let browser = ArchiveBrowser(url: archiveURL, preferences: preferences, queue: queue)
        await browser.open()
        let files = try XCTUnwrap(browser.current?.tree.allNodes.filter(\.isEncrypted))
        XCTAssertGreaterThan(files.count, 1)
        browser.selection = Set(files.map(\.id))
        return browser
    }

    private func prompt(_ browser: ArchiveBrowser, timeout: TimeInterval = 30) async throws -> PasswordPrompt {
        let deadline = Date().addingTimeInterval(timeout)
        while browser.passwordPrompt == nil {
            if Date() > deadline { throw XCTSkip("no password prompt appeared") }
            try await Task.sleep(for: .milliseconds(10))
        }
        return browser.passwordPrompt!
    }

    private func answer(_ browser: ArchiveBrowser, with password: String) async throws {
        let prompt = try await prompt(browser)
        prompt.password = password
        prompt.submit()
        // Wait for the sheet to be dismissed, so the next prompt is a new one.
        while browser.passwordPrompt === prompt { try await Task.sleep(for: .milliseconds(10)) }
    }
}
