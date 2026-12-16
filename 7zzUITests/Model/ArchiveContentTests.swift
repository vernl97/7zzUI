//
//  ArchiveContentTests.swift
//  7zzUITests
//
//  Content sniffing over runtime-generated archives and lookalike documents.
//

import XCTest

@testable import _7zzUI

final class ArchiveContentTests: XCTestCase {
    private var fixtures: Fixtures!

    override func setUpWithError() throws {
        fixtures = try Fixtures()
    }

    override func tearDown() {
        fixtures?.destroy()
        fixtures = nil
    }

    // MARK: - Recognising archives

    func testGeneratedArchivesAreDetectedWhenRenamedToDatOrLeftExtensionless() async throws {
        let sevenZip = fixtures.path("sample.7z")
        try await Archive.create(at: sevenZip, from: [fixtures.tree], format: "7z")
        let zip = fixtures.path("sample.zip")
        try await Archive.create(at: zip, from: [fixtures.tree], format: "zip")
        let tar = fixtures.path("sample.tar")
        try await Archive.create(at: tar, from: [fixtures.tree], format: "tar")
        let gzip = fixtures.path("sample.gz")
        try await Archive.create(at: gzip, from: [tar], format: "gzip")

        let archives = [
            ("7z", sevenZip), ("zip", zip), ("tar", tar), ("gzip", gzip),
        ]
        let manager = FileManager.default
        for (name, archive) in archives {
            let dat = fixtures.path("\(name)-copy.dat")
            let bare = fixtures.path("\(name)-copy")
            try manager.copyItem(at: archive, to: dat)
            try manager.copyItem(at: archive, to: bare)
            XCTAssertTrue(ArchiveContent.hasArchiveSignature(at: dat), "\(name) as .dat")
            XCTAssertTrue(ArchiveContent.hasArchiveSignature(at: bare), "\(name) without extension")
        }
    }

    // MARK: - Rejections

    func testPlainTextRandomBlobEmptyDirectoryAndMissingAreRejected() throws {
        let text = fixtures.path("notes.txt")
        try Fixtures.files["hello.txt"]!.write(to: text, atomically: true, encoding: .utf8)
        XCTAssertFalse(ArchiveContent.hasArchiveSignature(at: text))

        var blob = Data(count: 8192)
        blob.withUnsafeMutableBytes { buffer in
            arc4random_buf(buffer.baseAddress, buffer.count)
        }
        let random = fixtures.path("random.bin")
        try blob.write(to: random)
        XCTAssertFalse(ArchiveContent.hasArchiveSignature(at: random))

        let empty = fixtures.path("empty.dat")
        try Data().write(to: empty)
        XCTAssertFalse(ArchiveContent.hasArchiveSignature(at: empty))

        XCTAssertFalse(ArchiveContent.hasArchiveSignature(at: fixtures.tree))
        XCTAssertFalse(
            ArchiveContent.hasArchiveSignature(at: fixtures.path("does-not-exist.dat")))
    }

    func testGuardedDocumentExtensionsAreRejectedDespiteZipMagic() throws {
        let guarded = [
            "docx", "docm", "xlsx", "xlsm", "pptx", "pptm",
            "odt", "ods", "odp", "epub", "pages", "numbers", "key", "sketch",
        ]
        var contents = Data([0x50, 0x4B, 0x03, 0x04])
        contents.append(Data("not really an archive".utf8))
        for ext in guarded {
            let url = fixtures.path("document.\(ext)")
            try contents.write(to: url)
            XCTAssertFalse(ArchiveContent.hasArchiveSignature(at: url), "\(ext) must be guarded")
        }
    }

    func testExecutableLookalikeIsRejected() throws {
        let exe = fixtures.path("tool.exe")
        try Data("MZ executable header and padding".utf8).write(to: exe)
        XCTAssertFalse(ArchiveContent.hasArchiveSignature(at: exe))
    }
}
