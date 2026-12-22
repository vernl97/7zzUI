import Foundation
import SevenZipCore
import SevenZipKit
import XCTest

@testable import _7zzUI

extension ArchiveNamingTests {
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

    // MARK: - The only top-level entry

    func testTheSoleRootIsTheFirstComponentOfEveryPath() {
        XCTAssertEqual(ArchiveNaming.soleRoot(of: ["a/b", "a", "a/c/d"]), "a")
        XCTAssertEqual(ArchiveNaming.soleRoot(of: ["/a/b", "a//c", "//a/"]), "a", "stray slashes name nothing")
        XCTAssertEqual(ArchiveNaming.soleRoot(of: ["", "/", "a"]), "a", "nor does an empty path")
        XCTAssertEqual(ArchiveNaming.soleRoot(of: ["./a", "./b"]), ".")
        XCTAssertEqual(
            ArchiveNaming.soleRoot(of: ["re\u{301}sume/a", "r\u{E9}sume/b"]), "re\u{301}sume",
            "one name however its accent is stored")
        XCTAssertNil(ArchiveNaming.soleRoot(of: ["a/b", "ab"]))
        XCTAssertNil(ArchiveNaming.soleRoot(of: ["a", "A"]))
        XCTAssertNil(ArchiveNaming.soleRoot(of: ["", "/"]))
        XCTAssertNil(ArchiveNaming.soleRoot(of: []))
    }

    func testATarbombIsKnownByItsFirstEntries() {
        var read = 0
        let paths = (0..<1_000).lazy.map { index -> String in
            read += 1
            return "file\(index)"
        }
        XCTAssertNil(ArchiveNaming.soleRoot(of: paths))
        XCTAssertEqual(read, 2, "the second top-level name settles it")
    }
}
