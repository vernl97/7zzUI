//
//  ArchiveNamingTests.swift
//  7zzUITests
//
//  Naming decisions that have a right answer: where an extraction
//  lands, and what a new archive is called.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

final class ArchiveNamingTests: XCTestCase {
    var fixtures: Fixtures!

    override func setUpWithError() throws {
        fixtures = try Fixtures()
    }

    override func tearDown() {
        fixtures?.destroy()
        fixtures = nil
    }

    // MARK: - Stems

    func testStemStripsOneArchiveExtension() {
        XCTAssertEqual(ArchiveNaming.stem(of: URL(filePath: "/a/report.7z")), "report")
        XCTAssertEqual(ArchiveNaming.stem(of: URL(filePath: "/a/report.zip")), "report")
    }

    func testStemStripsCompoundExtensions() {
        XCTAssertEqual(ArchiveNaming.stem(of: URL(filePath: "/a/site.tar.gz")), "site")
        XCTAssertEqual(ArchiveNaming.stem(of: URL(filePath: "/a/site.tar.xz")), "site")
        XCTAssertEqual(ArchiveNaming.stem(of: URL(filePath: "/a/site.tgz")), "site")
    }

    func testStemLeavesNamesThatOnlyLookLikeExtensions() {
        // `2026` is not a format, so the dot is part of the name.
        XCTAssertEqual(ArchiveNaming.stem(of: URL(filePath: "/a/notes.2026.zip")), "notes.2026")
        XCTAssertEqual(ArchiveNaming.stem(of: URL(filePath: "/a/plain")), "plain")
        XCTAssertEqual(ArchiveNaming.stem(of: URL(filePath: "/a/site.tgz.aa")), "site")
    }

    // MARK: - Drop classification

    func testDropTreatsArchivesAsExtractable() throws {
        let archive = fixtures.path("thing.7z")
        try Data().write(to: archive)
        XCTAssertTrue(ArchiveNaming.looksLikeArchive(archive))
    }

    /// `split` names its pieces `.aa`, `.ab`…; the first one opens the set.
    func testDropTreatsTheFirstSplitPieceAsAnArchive() throws {
        XCTAssertTrue(ArchiveNaming.looksLikeArchive(fixtures.path("site.tgz.aa")))
        XCTAssertFalse(ArchiveNaming.looksLikeArchive(fixtures.path("site.tgz.ab")))
        XCTAssertFalse(ArchiveNaming.looksLikeArchive(fixtures.path("notes.aa")))
    }

    func testDropDoesNotTreatFoldersOrPlainFilesAsArchives() throws {
        XCTAssertFalse(ArchiveNaming.looksLikeArchive(fixtures.tree))
        let document = fixtures.tree.appendingPathComponent("hello.txt")
        XCTAssertFalse(ArchiveNaming.looksLikeArchive(document))
    }

    func testDropIgnoresTheFormatsTheEngineClaimsButNobodyMeans() throws {
        // The engine really can open a PE image, and offering to unpack one
        // because it was dragged in would be a bad guess.
        let executable = fixtures.path("tool.exe")
        try Data().write(to: executable)
        XCTAssertTrue(
            ArchiveNaming.engineExtensions.contains("exe"),
            "the engine is expected to claim .exe; if it stopped, this test is moot")
        XCTAssertFalse(ArchiveNaming.looksLikeArchive(executable))
    }

    // MARK: - Unique names

    func testUniqueLeavesAFreeNameAlone() {
        let free = fixtures.path("nothing-here")
        XCTAssertEqual(ArchiveNaming.unique(free), free)
    }

    func testUniqueStepsAsideForWhatIsAlreadyThere() throws {
        let taken = fixtures.path("taken.7z")
        try Data().write(to: taken)
        XCTAssertEqual(ArchiveNaming.unique(taken).lastPathComponent, "taken 2.7z")

        try Data().write(to: fixtures.path("taken 2.7z"))
        XCTAssertEqual(ArchiveNaming.unique(taken).lastPathComponent, "taken 3.7z")
    }

    /// Split output only ever writes `name.7z.001` and on, so a second split
    /// under the same name must see the first one's volumes as taken — and
    /// the whole job must then go through rather than fail in the engine.
    func testSplitOutputStepsAsideForAnEarlierSplit() async throws {
        let first = fixtures.path("split.7z")
        try await Archive.create(
            at: first, from: [fixtures.tree], format: "7z", level: .store,
            volumeSize: 100 * 1024)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertEqual(ArchiveNaming.unique(first), first, "without volumes only the name itself counts")

        let second = ArchiveNaming.unique(first, splitIntoVolumes: true)
        XCTAssertEqual(second.lastPathComponent, "split 2.7z")
        try await Archive.create(
            at: second, from: [fixtures.tree], format: "7z", level: .store,
            volumeSize: 100 * 1024)
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.appendingPathExtension("001").path))
    }

}
