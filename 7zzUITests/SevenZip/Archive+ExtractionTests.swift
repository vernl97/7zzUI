//
//  Archive+ExtractionTests.swift
//  7zzUITests
//
//  Partial extraction and progress: writing a single entry, flattening
//  paths, and reporting how much of the archive was read.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

final class ArchiveExtractionTests: XCTestCase {
    private var fixtures: Fixtures!

    override func setUpWithError() throws {
        fixtures = try Fixtures()
    }

    override func tearDown() {
        fixtures.destroy()
        fixtures = nil
    }

    // MARK: - Partial extraction

    /// Selecting by index is the point of embedding the library: one entry out
    /// of a solid block costs one entry, even though the engine has to decode
    /// the block to reach it.
    func testExtractingASingleEntryWritesOnlyThatEntry() async throws {
        let url = fixtures.path("partial.7z")
        try await Archive.create(at: url, from: [fixtures.tree], format: "7z")
        let archive = try await Archive.open(url)

        let hello = try XCTUnwrap(archive.entries.first { $0.path.hasSuffix("hello.txt") })
        let destination = fixtures.path("out-partial")
        let outcome = try await archive.extract(IndexSet(integer: Int(hello.index)), to: destination)

        XCTAssertEqual(outcome.files, 1)
        XCTAssertEqual(outcome.bytes, UInt64(Fixtures.files["hello.txt"]!.utf8.count))
        XCTAssertGreaterThan(
            outcome.processedBytes, outcome.bytes,
            "a solid block has to be decoded to reach one entry")

        let written = try FileManager.default.subpathsOfDirectory(atPath: destination.path)
            .filter { !$0.hasSuffix("/") }
        XCTAssertEqual(written.sorted(), ["tree", "tree/hello.txt"])
    }

    func testExtractionWithThreadLimitStillRoundTrips() async throws {
        let url = fixtures.path("thread-limit.7z")
        try await Archive.create(at: url, from: [fixtures.tree], format: "7z")
        let archive = try await Archive.open(url)

        for limit in [nil, 0, 1, 2] as [Int?] {
            let label = limit.map(String.init) ?? "auto"
            let destination = fixtures.path("out-thread-\(label)")
            let outcome = try await archive.extract(to: destination, threadLimit: limit)
            XCTAssertTrue(outcome.entryErrors.isEmpty, "\(outcome.entryErrors)")
            XCTAssertEqual(
                Fixtures.differences(
                    between: fixtures.tree,
                    and: destination.appendingPathComponent("tree")),
                [], "threadLimit \(limit.map(String.init) ?? "nil")")
        }
    }

    func testReusingAnArchiveResetsThreadLimitAcrossMixedOrders() async throws {
        for format in ["7z", "zip"] {
            let url = fixtures.path("thread-reuse.\(format)")
            try await Archive.create(at: url, from: [fixtures.tree], format: format)
            let archive = try await Archive.open(url)

            // Limit -> automatic -> limit -> automatic: reusing one archive
            // must reset the handler's sticky mt state every time.
            let order: [(String, Int?)] = [
                ("one", 1), ("nil", nil), ("two", 2), ("zero", 0), ("one-again", 1),
            ]
            for (label, limit) in order {
                let destination = fixtures.path("out-reuse-\(format)-\(label)")
                let outcome = try await archive.extract(to: destination, threadLimit: limit)
                XCTAssertTrue(
                    outcome.entryErrors.isEmpty,
                    "\(format) \(label): \(outcome.entryErrors)")
                XCTAssertEqual(
                    Fixtures.differences(
                        between: fixtures.tree,
                        and: destination.appendingPathComponent("tree")),
                    [], "\(format) \(label)")
            }
        }
    }

    func testFlatteningDropsTheDirectoryStructure() async throws {
        let url = fixtures.path("flat.7z")
        try await Archive.create(at: url, from: [fixtures.tree], format: "7z")
        let archive = try await Archive.open(url)

        let destination = fixtures.path("out-flat")
        try await archive.extract(to: destination, paths: .flatten)

        let nested = destination.appendingPathComponent("nested.txt")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: nested.path),
            "sub/nested.txt should land at the top level")
    }

    // MARK: - Progress

    /// gzip only learns its sizes by decoding to the end, so it never
    /// reports a total; how far through the file it has read is what the
    /// progress window's bar and time left fall back on.
    func testGzipExtractionReportsHowMuchOfTheArchiveWasRead() async throws {
        let tar = fixtures.path("progress.tar")
        try await Archive.create(at: tar, from: [fixtures.tree], format: "tar")
        let url = fixtures.path("progress.tar.gz")
        try await Archive.create(at: url, from: [tar], format: "gzip")
        let size = try XCTUnwrap(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize)

        let reports = Reports()
        _ = try await Archive.open(url).extract(
            to: fixtures.path("out-progress"),
            onProgress: { reports.append($0) })

        let all = reports.all
        XCTAssertFalse(all.isEmpty)
        XCTAssertTrue(all.allSatisfy { $0.archiveSize == UInt64(size) })
        XCTAssertGreaterThan(all.map(\.archiveBytesRead).max() ?? 0, 0)
        XCTAssertTrue(all.allSatisfy { $0.archiveBytesRead <= $0.archiveSize })
    }

    // MARK: - Symlinks

    func testFrameworkStyleChainedSymlinksExtractCleanly() async throws {
        // The shape every .framework bundle has: Zebra -> Versions/Current/Zebra
        // where Versions/Current -> A. It is named Zebra so it sorts after
        // Versions/Current and reliably triggers 7-Zip's link-via-link check.
        let framework = fixtures.path("Zebra.framework")
        let versionsA = framework.appendingPathComponent("Versions/A")
        try FileManager.default.createDirectory(at: versionsA, withIntermediateDirectories: true)
        try "binary\n".write(
            to: versionsA.appendingPathComponent("Zebra"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            atPath: framework.appendingPathComponent("Versions/Current").path,
            withDestinationPath: "A")
        try FileManager.default.createSymbolicLink(
            atPath: framework.appendingPathComponent("Zebra").path,
            withDestinationPath: "Versions/Current/Zebra")

        let url = fixtures.path("framework.zip")
        try await Archive.create(at: url, from: [framework], format: "zip")
        let archive = try await Archive.open(url)

        let destination = fixtures.path("out-framework")
        try await archive.extract(to: destination)

        let extracted = destination.appendingPathComponent("Zebra.framework")
        assertSymlink(
            extracted.appendingPathComponent("Versions/Current"), pointsTo: "A")
        assertSymlink(
            extracted.appendingPathComponent("Zebra"), pointsTo: "Versions/Current/Zebra")
        XCTAssertEqual(
            try String(
                contentsOf: extracted.appendingPathComponent("Zebra"), encoding: .utf8),
            "binary\n", "the contents behind the chain")
    }

    func testRelativeParentSymlinkInsideRootExtractsCleanly() async throws {
        let tree = fixtures.path("parent-tree")
        try FileManager.default.createDirectory(
            at: tree.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try "hello\n".write(
            to: tree.appendingPathComponent("hello.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            atPath: tree.appendingPathComponent("sub/up.txt").path,
            withDestinationPath: "../hello.txt")

        let url = fixtures.path("parent-link.zip")
        try await Archive.create(at: url, from: [tree], format: "zip")

        let destination = fixtures.path("out-parent-link")
        try await Archive.open(url).extract(to: destination)

        assertSymlink(
            destination.appendingPathComponent("parent-tree/sub/up.txt"),
            pointsTo: "../hello.txt")
    }

    func testDangerousSymlinksRemainBlocked() async throws {
        // An absolute target. 7-Zip does not error on these below level 20: it
        // strips the leading `/` and re-roots the link under the extraction
        // folder, so the guard to assert is that it never points at /etc/hosts.
        let absTree = fixtures.path("abs-tree")
        try FileManager.default.createDirectory(at: absTree, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: absTree.appendingPathComponent("abs").path,
            withDestinationPath: "/etc/hosts")
        let absURL = fixtures.path("abs.zip")
        try await Archive.create(at: absURL, from: [absTree], format: "zip")

        let absDestination = fixtures.path("out-abs")
        try await Archive.open(absURL).extract(to: absDestination)
        let absExtracted = absDestination.appendingPathComponent("abs-tree/abs")
        if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: absExtracted.path) {
            XCTAssertNotEqual(target, "/etc/hosts", "the absolute target must be blocked")
            XCTAssertTrue(
                target.hasPrefix(absDestination.path + "/"),
                "the absolute target was re-rooted: \(target)")
        }

        // A relative target that escapes the extraction root. The `sub` folder
        // itself is the source, so the entry is `sub/escape` and `../../`
        // really leaves the destination -- a wrapper folder would absorb one.
        let escapeTree = fixtures.path("escape-tree")
        let sub = escapeTree.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: sub.appendingPathComponent("escape").path,
            withDestinationPath: "../../outside")
        let escapeURL = fixtures.path("escape.zip")
        try await Archive.create(at: escapeURL, from: [sub], format: "zip")

        let escapeDestination = fixtures.path("out-escape")
        let escapeArchive = try await Archive.open(escapeURL)
        await assertExtractThrows(escapeArchive, to: escapeDestination)
        assertNotSymbolicLink(escapeDestination.appendingPathComponent("sub/escape"))
    }

    private func assertSymlink(
        _ url: URL, pointsTo expected: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual(
            attributes?[.type] as? FileAttributeType, .typeSymbolicLink,
            "\(url.path) should be a symlink", file: file, line: line)
        XCTAssertEqual(
            try? FileManager.default.destinationOfSymbolicLink(atPath: url.path), expected,
            file: file, line: line)
    }

    private func assertNotSymbolicLink(
        _ url: URL, file: StaticString = #filePath, line: UInt = #line
    ) {
        if let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) {
            XCTFail("\(url.path) was created as a symlink to \(destination)", file: file, line: line)
        }
    }

    private func assertExtractThrows(
        _ archive: Archive, to destination: URL,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            _ = try await archive.extract(to: destination)
            XCTFail("expected extraction to throw, but it succeeded", file: file, line: line)
        } catch {
            // The dangerous link was refused: that is the expected outcome.
        }
    }

    // MARK: - Partial failures

    func testAPartlyDamagedArchiveSaysWhatItLost() async throws {
        let box = fixtures.path("parts")
        try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
        for name in ["a", "b", "c"] {
            try Data(repeating: UInt8(name.utf8.first!), count: 4096).write(to: box.appending(component: name))
        }
        let url = fixtures.path("parts.zip")
        try await Archive.create(at: url, from: [box], format: "zip", level: .store)
        var bytes = try Data(contentsOf: url)
        let middle = try XCTUnwrap(bytes.range(of: Data(repeating: UInt8(ascii: "b"), count: 64)))
        bytes[middle.lowerBound + 32] ^= 0xFF
        try bytes.write(to: url)

        do {
            _ = try await Archive.open(url).extract(to: fixtures.path("parts-out"))
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error.sevenZipCode, .damaged)
            let outcome = try XCTUnwrap(error.partialOutcome)
            XCTAssertEqual(outcome.files, 2)
            XCTAssertEqual(outcome.entryErrors.count, 1)
        }
    }
}

/// Progress arrives on the archive's queue; collect it behind a lock.
nonisolated private final class Reports: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ArchiveProgress] = []

    func append(_ progress: ArchiveProgress) {
        lock.withLock { items.append(progress) }
    }

    var all: [ArchiveProgress] { lock.withLock { items } }
}
