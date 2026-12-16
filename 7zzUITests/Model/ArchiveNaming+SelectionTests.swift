//
//  ArchiveNaming+SelectionTests.swift
//  7zzUITests
//
//  Where a browser selection lands: the shared parent folder the engine
//  strips before writing the entries.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

final class ArchiveNamingSelectionTests: XCTestCase {
    private var fixtures: Fixtures!
    private var archive: URL!

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try Fixtures()
        archive = fixtures.path("tree.7z")
        try await Archive.create(at: archive, from: [fixtures.tree])
    }

    override func tearDown() async throws {
        fixtures?.destroy()
        fixtures = nil
        archive = nil
        try await super.tearDown()
    }

    func testSelectionInDifferentSubfoldersStripsTheSharedParent() async throws {
        let opened = try await Archive.open(archive)
        let indexes = try indexes(in: opened, paths: ["tree/sub", "tree/hello.txt"])

        XCTAssertEqual(
            Set(ArchiveNaming.selectionRelativePaths(entries: opened.entries, indexes: indexes)),
            Set(["sub", "hello.txt"]))
    }

    func testSingleNestedFileKeepsOnlyItsOwnName() async throws {
        let opened = try await Archive.open(archive)
        let indexes = try indexes(in: opened, paths: ["tree/sub/nested.txt"])

        XCTAssertEqual(
            ArchiveNaming.selectionRelativePaths(entries: opened.entries, indexes: indexes),
            ["nested.txt"])
    }

    func testSelectionAcrossTopFoldersKeepsEveryTopFolder() async throws {
        let opened = try await Archive.open(archive)
        let picked = try indexes(in: opened, paths: ["tree/sub/nested.txt", "tree/hello.txt"])
        let paths = ArchiveNaming.selectionRelativePaths(entries: opened.entries, indexes: picked)

        XCTAssertEqual(Set(paths), Set(["sub/nested.txt", "hello.txt"]))
        let whole = try indexes(in: opened, paths: ["tree", "tree/hello.txt", "tree/sub/nested.txt"])
        let wholePaths = ArchiveNaming.selectionRelativePaths(entries: opened.entries, indexes: whole)
        XCTAssertEqual(Set(wholePaths), Set(["tree", "tree/hello.txt", "tree/sub/nested.txt"]))
    }

    func testEmptySelectionHasNoPaths() async throws {
        let opened = try await Archive.open(archive)
        XCTAssertEqual(
            ArchiveNaming.selectionRelativePaths(entries: opened.entries, indexes: IndexSet()), [])
    }

    private func indexes(in archive: Archive, paths: [String]) throws -> IndexSet {
        var indexes = IndexSet()
        for path in paths {
            let entry = try XCTUnwrap(archive.entries.first { $0.path == path }, "missing \(path)")
            indexes.insert(Int(entry.index))
        }
        return indexes
    }
}
