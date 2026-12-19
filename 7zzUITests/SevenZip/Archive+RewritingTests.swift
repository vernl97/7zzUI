//
//  Archive+RewritingTests.swift
//  7zzUITests
//
//  Rewriting with a per-operation thread cap: deleting, renaming and adding
//  still produce archives that round-trip.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

final class ArchiveRewritingTests: XCTestCase {
    private var fixtures: Fixtures!

    override func setUpWithError() throws {
        fixtures = try Fixtures()
    }

    override func tearDown() {
        fixtures.destroy()
        fixtures = nil
    }

    func testRewritingWithALowThreadCapRoundTrips() async throws {
        let cap = min(2, Preferences.maxThreadsPerOperationLimit)
        for format in ["7z", "zip"] {
            let source = fixtures.path("rewrite-source.\(format)")
            try await Archive.create(at: source, from: [fixtures.tree], format: format)
            let archive = try await Archive.open(source)
            let hello = try XCTUnwrap(archive.entries.first { $0.path == "tree/hello.txt" })
            let blob = try XCTUnwrap(archive.entries.first { $0.path == "tree/blob.bin" })

            // Delete one entry with a cap.
            let deleted = fixtures.path("rewrite-deleted.\(format)")
            let deleteOutcome = try await archive.writeDeleting(
                IndexSet(integer: Int(blob.index)), to: deleted, threadLimit: cap)
            XCTAssertTrue(deleteOutcome.entryErrors.isEmpty, "\(deleteOutcome.entryErrors)")
            let afterDelete = try await Archive.open(deleted)
            XCTAssertFalse(afterDelete.entries.contains { $0.path == "tree/blob.bin" })
            XCTAssertTrue(afterDelete.entries.contains { $0.path == "tree/hello.txt" })

            // Rename one entry with a cap, checking its contents survive.
            let renamed = fixtures.path("rewrite-renamed.\(format)")
            let renameOutcome = try await archive.writeRenaming(
                [Int(hello.index): "tree/greeting.txt"], to: renamed, threadLimit: cap)
            XCTAssertTrue(renameOutcome.entryErrors.isEmpty, "\(renameOutcome.entryErrors)")
            let renamedArchive = try await Archive.open(renamed)
            XCTAssertFalse(renamedArchive.entries.contains { $0.path == "tree/hello.txt" })
            let renamedDestination = fixtures.path("rewrite-renamed-out-\(format)")
            try await renamedArchive.extract(to: renamedDestination)
            XCTAssertEqual(
                try String(
                    contentsOf: renamedDestination.appending(path: "tree/greeting.txt"),
                    encoding: .utf8),
                Fixtures.files["hello.txt"])

            // Add a file with a cap.
            let extra = fixtures.path("rewrite-extra-\(format).txt")
            try "added with a cap\n".write(to: extra, atomically: true, encoding: .utf8)
            let added = fixtures.path("rewrite-added.\(format)")
            let addOutcome = try await archive.writeAdding(
                [extra], inFolder: "tree/sub", onlyIfNewer: false,
                to: added, threadLimit: cap)
            XCTAssertTrue(addOutcome.entryErrors.isEmpty, "\(addOutcome.entryErrors)")
            let addedArchive = try await Archive.open(added)
            XCTAssertTrue(
                addedArchive.entries.contains {
                    $0.path == "tree/sub/\(extra.lastPathComponent)"
                })
            let addedDestination = fixtures.path("rewrite-added-out-\(format)")
            try await addedArchive.extract(to: addedDestination)
            XCTAssertEqual(
                try String(
                    contentsOf: addedDestination.appending(
                        path: "tree/sub/\(extra.lastPathComponent)"),
                    encoding: .utf8),
                "added with a cap\n")
        }
    }

    func testRewritingWithDefaultAutomaticThreadLimitStillWorks() async throws {
        let source = fixtures.path("rewrite-auto-source.7z")
        try await Archive.create(at: source, from: [fixtures.tree], format: "7z")
        let archive = try await Archive.open(source)
        let hello = try XCTUnwrap(archive.entries.first { $0.path == "tree/hello.txt" })
        let renamed = fixtures.path("rewrite-auto-renamed.7z")
        let outcome = try await archive.writeRenaming(
            [Int(hello.index): "tree/automatic.txt"], to: renamed)
        XCTAssertTrue(outcome.entryErrors.isEmpty, "\(outcome.entryErrors)")
        let reopened = try await Archive.open(renamed)
        XCTAssertTrue(reopened.entries.contains { $0.path == "tree/automatic.txt" })
    }
}
