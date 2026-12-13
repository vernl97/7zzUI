//
//  ArchiveEditorTests+Helpers.swift
//  7zzUITests
//
//  The scaffolding the in-place editing tests share: making an archive from
//  the fixtures, opening it in a browser, and reading entries back.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
extension ArchiveEditorTests {
    func make(_ name: String) async throws -> URL {
        let url = fixtures.path(name)
        try await Archive.create(at: url, from: [fixtures.tree])
        return url
    }

    func open(_ url: URL) async throws -> ArchiveBrowser {
        let browser = ArchiveBrowser(url: url, preferences: preferences, queue: queue)
        await browser.open()
        XCTAssertEqual(browser.phase, .ready)
        XCTAssertNil(browser.editBlockedReason)
        return browser
    }

    func node(_ browser: ArchiveBrowser, _ path: String) throws -> ArchiveNode {
        try XCTUnwrap(browser.current?.tree.allNodes.first { $0.path == path }, "no \(path)")
    }

    func paths(in url: URL) async throws -> Set<String> {
        Set(try await Archive.open(url).entries.map(\.path))
    }

    func text(of path: String, in url: URL) async throws -> String {
        let archive = try await Archive.open(url)
        let entry = try XCTUnwrap(archive.entries.first { $0.path == path })
        let destination = fixtures.path("read-\(UUID().uuidString)")
        try await archive.extract(IndexSet(integer: Int(entry.index)), to: destination, paths: .flatten)
        return try String(
            contentsOf: destination.appending(component: (path as NSString).lastPathComponent),
            encoding: .utf8)
    }

    /// The listed fixture files come back with the right bytes.
    func assertContents(
        of url: URL, match files: [String],
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let destination = fixtures.path("check-\(UUID().uuidString)")
        try await Archive.open(url).extract(to: destination)
        for name in files {
            let actual = try? String(contentsOf: destination.appending(path: "tree/\(name)"), encoding: .utf8)
            XCTAssertEqual(actual, Fixtures.files[name], name, file: file, line: line)
        }
    }

    func answer(_ browser: ArchiveBrowser, _ password: String) async throws {
        let deadline = Date().addingTimeInterval(30)
        while browser.passwordPrompt == nil {
            if Date() > deadline {
                XCTFail("no password prompt")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        browser.passwordPrompt?.password = password
        browser.passwordPrompt?.submit()
    }
}
