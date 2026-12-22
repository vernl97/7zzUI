//
//  Archive+PreviewTests.swift
//  7zzUITests
//
//  The bounded Quick Look listing: whole-archive totals, the capped rows
//  kept for display, and cancellation and password errors.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

final class ArchivePreviewTests: XCTestCase {
    private var fixtures: Fixtures!

    override func setUpWithError() throws {
        fixtures = try Fixtures()
    }

    override func tearDown() {
        fixtures.destroy()
        fixtures = nil
    }

    func testPreviewListingTotalsAndRowsMatchTheArchive() throws {
        let url = fixtures.path("preview.7z")
        try createArchive(at: url, format: "7z")
        let archive = try SZKArchive(at: url, passwordProvider: nil, isCancelled: nil)
        let listing = try SZKArchive.previewListing(
            at: url,
            maximumSorted: 20_000,
            maximumRows: 500,
            passwordProvider: nil,
            isCancelled: nil)

        XCTAssertEqual(listing.formatName, archive.formatName)
        XCTAssertEqual(listing.physicalSize, archive.physicalSize)
        XCTAssertEqual(Int(listing.entryCount), archive.entries.count)

        let entries = archive.entries
        let files = entries.filter { !$0.isDirectory }
        let expectedBytes = files.reduce(UInt64(0)) { total, entry in
            let (sum, overflow) = total.addingReportingOverflow(entry.uncompressedSize?.uint64Value ?? 0)
            return overflow ? UInt64.max : sum
        }
        XCTAssertEqual(Int(listing.fileCount), files.count)
        XCTAssertEqual(listing.totalBytes, expectedBytes)
        XCTAssertEqual(listing.hasEncrypted, entries.contains(where: \.isEncrypted))

        XCTAssertEqual(listing.entries.count, entries.count)
        for (listed, original) in zip(listing.entries, entries) {
            XCTAssertEqual(listed.index, original.index)
            XCTAssertEqual(listed.path, original.path)
            XCTAssertEqual(listed.isDirectory, original.isDirectory)
            XCTAssertEqual(listed.isEncrypted, original.isEncrypted)
            XCTAssertEqual(listed.uncompressedSize, original.uncompressedSize)
            XCTAssertEqual(listed.modificationDate, original.modificationDate)
            XCTAssertNil(listed.compressedSize, "preview rows keep only the displayed fields")
            XCTAssertNil(listed.checksum)
            XCTAssertNil(listed.posixPermissions)
            XCTAssertTrue(listed.method.isEmpty)
        }
    }

    func testPreviewListingCapsRowsAboveSortedLimitButKeepsTotals() throws {
        let url = fixtures.path("capped.7z")
        try createArchive(at: url, format: "7z")
        let archive = try SZKArchive(at: url, passwordProvider: nil, isCancelled: nil)
        let totalEntries = archive.entries.count
        XCTAssertGreaterThan(totalEntries, 2)

        let sorted = try SZKArchive.previewListing(
            at: url,
            maximumSorted: 10_000,
            maximumRows: 2,
            passwordProvider: nil,
            isCancelled: nil)
        XCTAssertEqual(sorted.entries.count, totalEntries)

        let capped = try SZKArchive.previewListing(
            at: url,
            maximumSorted: 2,
            maximumRows: 1,
            passwordProvider: nil,
            isCancelled: nil)
        XCTAssertEqual(Int(capped.entryCount), totalEntries)
        XCTAssertEqual(capped.entries.count, 1)
        XCTAssertEqual(capped.entries.first?.path, archive.entries.first?.path)
        XCTAssertEqual(
            Int(capped.fileCount), archive.entries.filter { !$0.isDirectory }.count)
    }

    func testPreviewListingCanBeCancelled() throws {
        let url = fixtures.path("cancel-listing.7z")
        try createArchive(at: url, format: "7z")
        do {
            _ = try SZKArchive.previewListing(
                at: url,
                maximumSorted: 20_000,
                maximumRows: 500,
                passwordProvider: nil,
                isCancelled: { true })
            XCTFail("a cancelled listing should not succeed")
        } catch {
            XCTAssertEqual(error.sevenZipCode, .cancelled, "got \(error)")
        }
    }

    func testPreviewListingReportsPasswordRequired() throws {
        let url = fixtures.path("locked-preview.7z")
        try createArchive(at: url, format: "7z", password: "hunter2", encryptsHeader: true)
        do {
            _ = try SZKArchive.previewListing(
                at: url,
                maximumSorted: 20_000,
                maximumRows: 500,
                passwordProvider: nil,
                isCancelled: nil)
            XCTFail("an encrypted header should need a password")
        } catch {
            XCTAssertEqual(error.sevenZipCode, .passwordRequired, "got \(error)")
        }
    }

    private func createArchive(
        at url: URL, format: String, password: String? = nil, encryptsHeader: Bool = false
    ) throws {
        var outcome: SZKOutcome?
        let options = SZKCreateOptions()
        options.formatName = format
        options.level = .store
        options.password = password
        options.encryptsHeader = encryptsHeader
        try SZKArchive.createArchive(
            at: url,
            from: [fixtures.tree],
            options: options,
            progress: nil,
            outcome: &outcome)
    }
}
