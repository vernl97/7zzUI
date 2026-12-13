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
