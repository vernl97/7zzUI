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
    private var fixtures: Fixtures!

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

    // MARK: - Where an extraction lands

    /// One top-level folder unpacks in place: wrapping `tree/` in a folder
    /// called `tree` is the double folder everyone complains about.
    func testSingleRootedArchiveUnpacksInPlace() async throws {
        let archive = fixtures.path("tree.7z")
        try await Archive.create(at: archive, from: [fixtures.tree])
        let opened = try await Archive.open(archive)

        let base = fixtures.path("landing")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        XCTAssertEqual(
            ArchiveNaming.extractionDestination(
                entries: opened.entries,
                archive: archive,
                in: base),
            base)
    }

    /// …unless the name is taken, in which case merging silently would be
    /// the wrong kind of helpful.
    func testSingleRootedArchiveMakesItsOwnFolderWhenTheNameIsTaken() async throws {
        let archive = fixtures.path("tree.7z")
        try await Archive.create(at: archive, from: [fixtures.tree])
        let opened = try await Archive.open(archive)

        let base = fixtures.path("landing")
        try FileManager.default.createDirectory(
            at: base.appendingPathComponent("tree"),
            withIntermediateDirectories: true)

        // Named after the archive, and stepped aside from the folder that is
        // already there.
        XCTAssertEqual(
            ArchiveNaming.extractionDestination(
                entries: opened.entries,
                archive: archive,
                in: base
            ).lastPathComponent,
            "tree 2")
    }

    /// A tarbomb gets a folder, so it cannot scatter over the Desktop.
    func testMultiRootedArchiveGetsAFolderNamedAfterItself() async throws {
        let archive = fixtures.path("loose.7z")
        let sources = [
            fixtures.tree.appendingPathComponent("hello.txt"),
            fixtures.tree.appendingPathComponent("blob.bin"),
        ]
        try await Archive.create(at: archive, from: sources)
        let opened = try await Archive.open(archive)

        let base = fixtures.path("landing")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        XCTAssertEqual(
            ArchiveNaming.extractionDestination(
                entries: opened.entries,
                archive: archive,
                in: base),
            base.appendingPathComponent("loose"))
    }

    func testExtractionTargetPointsToExtractedItemForSingleRootAndFolderForMultiRoot() async throws {
        let singleArchive = fixtures.path("tree.7z")
        try await Archive.create(at: singleArchive, from: [fixtures.tree])
        let singleOpened = try await Archive.open(singleArchive)

        let multiArchive = fixtures.path("loose.7z")
        try await Archive.create(
            at: multiArchive,
            from: [
                fixtures.tree.appendingPathComponent("hello.txt"),
                fixtures.tree.appendingPathComponent("blob.bin"),
            ])
        let multiOpened = try await Archive.open(multiArchive)

        let base = fixtures.path("landing")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        let singleTarget = ArchiveNaming.extractionTarget(
            entries: singleOpened.entries,
            archive: singleArchive,
            in: base)
        XCTAssertEqual(singleTarget.destination, base)
        XCTAssertEqual(singleTarget.result, base.appendingPathComponent("tree"))

        let multiTarget = ArchiveNaming.extractionTarget(
            entries: multiOpened.entries,
            archive: multiArchive,
            in: base)
        XCTAssertEqual(multiTarget.destination, base.appendingPathComponent("loose"))
        XCTAssertEqual(multiTarget.result, base.appendingPathComponent("loose"))
    }

    func testFlagOffSingleRootedArchiveUnpacksInPlace() async throws {
        let archive = fixtures.path("tree.7z")
        try await Archive.create(at: archive, from: [fixtures.tree])
        let opened = try await Archive.open(archive)
        let base = fixtures.path("landing")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        let target = ArchiveNaming.extractionTarget(
            entries: opened.entries,
            archive: archive,
            in: base,
            alwaysIntoSubfolder: false)
        XCTAssertEqual(target.destination, base)
        XCTAssertEqual(target.result, base.appendingPathComponent("tree"))
    }

    func testFlagOffMultiRootedArchiveGetsWrapper() async throws {
        let archive = fixtures.path("loose.7z")
        try await Archive.create(
            at: archive,
            from: [
                fixtures.tree.appendingPathComponent("hello.txt"),
                fixtures.tree.appendingPathComponent("blob.bin"),
            ])
        let opened = try await Archive.open(archive)
        let base = fixtures.path("landing")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        let target = ArchiveNaming.extractionTarget(
            entries: opened.entries,
            archive: archive,
            in: base,
            alwaysIntoSubfolder: false)
        XCTAssertEqual(target.destination, base.appendingPathComponent("loose"))
        XCTAssertEqual(target.result, base.appendingPathComponent("loose"))
    }

    func testFlagOnSingleTopLevelFileWrapsInArchiveNamedFolder() async throws {
        let archive = fixtures.path("single.7z")
        try await Archive.create(
            at: archive,
            from: [fixtures.tree.appendingPathComponent("hello.txt")])
        let opened = try await Archive.open(archive)
        let base = fixtures.path("landing")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        let target = ArchiveNaming.extractionTarget(
            entries: opened.entries,
            archive: archive,
            in: base,
            alwaysIntoSubfolder: true)
        XCTAssertEqual(target.destination, base.appendingPathComponent("single"))
        XCTAssertEqual(target.result, base.appendingPathComponent("single"))
    }

    func testFlagOnSingleTopLevelDirectoryWrapsEvenWhenFolderNameIsFree() async throws {
        let archive = fixtures.path("tree.7z")
        try await Archive.create(at: archive, from: [fixtures.tree])
        let opened = try await Archive.open(archive)
        let base = fixtures.path("landing")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        let target = ArchiveNaming.extractionTarget(
            entries: opened.entries,
            archive: archive,
            in: base,
            alwaysIntoSubfolder: true)
        XCTAssertEqual(target.destination, base.appendingPathComponent("tree"))
        XCTAssertEqual(target.result, base.appendingPathComponent("tree"))
    }

    func testFlagOnSingleTopLevelDirectoryStepsAsideForExistingFolder() async throws {
        let archive = fixtures.path("tree.7z")
        try await Archive.create(at: archive, from: [fixtures.tree])
        let opened = try await Archive.open(archive)
        let base = fixtures.path("landing")
        try FileManager.default.createDirectory(
            at: base.appendingPathComponent("tree"),
            withIntermediateDirectories: true)

        let target = ArchiveNaming.extractionTarget(
            entries: opened.entries,
            archive: archive,
            in: base,
            alwaysIntoSubfolder: true)
        XCTAssertEqual(target.destination.lastPathComponent, "tree 2")
        XCTAssertEqual(target.result.lastPathComponent, "tree 2")
        XCTAssertEqual(target.destination, target.result)
    }

    func testFlagOnMultiRootedArchiveGetsExactlyOneWrapper() async throws {
        let archive = fixtures.path("loose.7z")
        try await Archive.create(
            at: archive,
            from: [
                fixtures.tree.appendingPathComponent("hello.txt"),
                fixtures.tree.appendingPathComponent("blob.bin"),
            ])
        let opened = try await Archive.open(archive)
        let base = fixtures.path("landing")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        let target = ArchiveNaming.extractionTarget(
            entries: opened.entries,
            archive: archive,
            in: base,
            alwaysIntoSubfolder: true)
        XCTAssertEqual(target.destination, base.appendingPathComponent("loose"))
        XCTAssertEqual(target.result, base.appendingPathComponent("loose"))
    }

    // MARK: - Common parent

    func testCommonParentOfASelectionInOneFolder() {
        let parent = ArchiveNaming.commonParent(of: [
            URL(filePath: "/Users/x/Documents/a.txt"),
            URL(filePath: "/Users/x/Documents/b.txt"),
        ])
        XCTAssertEqual(parent?.path(percentEncoded: false), "/Users/x/Documents/")
    }

    func testCommonParentOfAScatteredSelectionClimbs() {
        let parent = ArchiveNaming.commonParent(of: [
            URL(filePath: "/Users/x/Documents/a.txt"),
            URL(filePath: "/Users/x/Downloads/b.txt"),
        ])
        XCTAssertEqual(parent?.path(percentEncoded: false), "/Users/x/")
    }

    /// The Finder menu's title promises a name without knowing the engine's
    /// longer list; the app has to make the same one.
    func testANewArchiveIsNamedAsTheFinderMenuSays() {
        for name in ["setup.exe", "notes.txt", "site.tar.gz", "backup.zip"] {
            XCTAssertEqual(
                ArchiveNaming.suggestedArchiveName(for: [URL(filePath: "/a/\(name)")]),
                ArchiveExtensions.stem(of: name))
        }
        XCTAssertEqual(ArchiveNaming.suggestedArchiveName(for: [URL(filePath: "/a/setup.exe")]), "setup.exe")
    }

    func testATakenTarNameIsNumberedBeforeBothExtensions() {
        let taken = URL(filePath: "/nowhere/site.tar.gz")
        XCTAssertEqual(
            ArchiveNaming.unique(taken, isReserved: { $0 == taken }).lastPathComponent, "site 2.tar.gz")
    }
}
