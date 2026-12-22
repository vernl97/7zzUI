//
//  Archive+ExtractionTotalsTests.swift
//  7zzUITests
//
//  Byte totals and cancellation while extracting a selection: folders,
//  duplicate archive paths, encrypted archives and large selections.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

final class ArchiveExtractionTotalsTests: XCTestCase {
    private var fixtures: Fixtures!

    override func setUpWithError() throws {
        fixtures = try Fixtures()
    }

    override func tearDown() {
        fixtures.destroy()
        fixtures = nil
    }

    func testSelectionWithFoldersAndARangeReportsOnlyFileBytes() async throws {
        let url = fixtures.path("folder-selection.tar")
        try makeTar([
            TarEntry(name: "dir/", data: Data(), isDirectory: true),
            TarEntry(name: "dir/a.txt", data: Data("alpha".utf8)),
            TarEntry(name: "dir/b.txt", data: Data("beta!".utf8)),
        ]).write(to: url)

        let archive = try await Archive.open(url)
        let destination = fixtures.path("out-folder-selection")
        let outcome = try await archive.extract(
            IndexSet(integersIn: 0..<archive.entries.count), to: destination)

        XCTAssertTrue(outcome.entryErrors.isEmpty, "\(outcome.entryErrors)")
        XCTAssertEqual(outcome.files, 2)
        XCTAssertEqual(outcome.folders, 1)
        XCTAssertEqual(outcome.bytes, 10)
        XCTAssertEqual(
            try String(contentsOf: destination.appending(path: "dir/a.txt"), encoding: .utf8),
            "alpha")
        XCTAssertEqual(
            try String(contentsOf: destination.appending(path: "dir/b.txt"), encoding: .utf8),
            "beta!")
    }

    func testDuplicatePathsKeepTheLaterEntrysSize() async throws {
        let url = fixtures.path("duplicates.tar")
        let short = Data("short".utf8)
        let longer = Data("longer content".utf8)
        try makeTar([
            TarEntry(name: "dup.txt", data: short),
            TarEntry(name: "dup.txt", data: longer),
        ]).write(to: url)

        let archive = try await Archive.open(url)
        let duplicates = archive.entries.filter { $0.path == "dup.txt" }
        XCTAssertEqual(duplicates.count, 2)
        let selection = IndexSet(duplicates.map { Int($0.index) })
        let destination = fixtures.path("out-duplicates")
        let outcome = try await archive.extract(
            selection, to: destination, overwrite: .overwrite)

        XCTAssertTrue(outcome.entryErrors.isEmpty, "\(outcome.entryErrors)")
        XCTAssertEqual(outcome.files, 2)
        XCTAssertEqual(outcome.bytes, UInt64(longer.count * 2))
    }

    func testSelectionInEncryptedArchiveReportsSelectedBytes() async throws {
        let url = fixtures.path("encrypted-selection.7z")
        try await Archive.create(
            at: url, from: [fixtures.tree], format: "7z",
            password: "secret", encryptsHeader: true)
        let provider: PasswordProvider = { "secret" }
        let archive = try await Archive.open(url, password: provider)
        let hello = try XCTUnwrap(archive.entries.first { $0.path.hasSuffix("hello.txt") })
        let destination = fixtures.path("out-encrypted-selection")
        let outcome = try await archive.extract(
            IndexSet(integer: Int(hello.index)), to: destination, password: provider)

        XCTAssertTrue(outcome.entryErrors.isEmpty, "\(outcome.entryErrors)")
        XCTAssertEqual(outcome.files, 1)
        XCTAssertEqual(outcome.bytes, UInt64(Fixtures.files["hello.txt"]!.utf8.count))
    }

    func testCancellingALargeSelectionStopsDuringPrescan() async throws {
        let count = 4200
        let entries = (0..<count).map {
            TarEntry(name: String(format: "f-%05d.txt", $0), data: Data("x".utf8))
        }
        let url = fixtures.path("large-selection.tar")
        try makeTar(entries).write(to: url)
        let archive = try await Archive.open(url)
        let selection = IndexSet(integersIn: 0..<archive.entries.count)

        let gate = PauseGate()
        defer { gate.resume() }
        let paused = EngineSignal()
        let destination = fixtures.path("out-large-selection-cancel")
        let task = Task {
            try await archive.extract(
                selection, to: destination, relativeToCommonParent: true, pauseGate: gate,
                onProgress: { _ in
                    if paused.signal() { gate.pause() }
                })
        }

        let reached = await paused.wait()
        XCTAssertTrue(reached, "extraction never reported progress")
        guard reached else {
            task.cancel()
            return
        }
        task.cancel()

        do {
            _ = try await awaiting(task)
            XCTFail("a cancelled large selection should not succeed")
        } catch {
            XCTAssertTrue(
                error is CancellationError || error.sevenZipCode == .cancelled,
                "got \(error)")
        }
        let written = (try? FileManager.default.contentsOfDirectory(atPath: destination.path)) ?? []
        XCTAssertEqual(written, [], "stopped before the first file")
    }
}
