//
//  Archive+EncryptionTests.swift
//  7zzUITests
//
//  Encrypted archives: contents and headers round-tripping, and the
//  failures a missing or wrong password produces while opening or
//  extracting.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

final class ArchiveEncryptionTests: XCTestCase {
    private var fixtures: Fixtures!

    override func setUpWithError() throws {
        fixtures = try Fixtures()
    }

    override func tearDown() {
        fixtures.destroy()
        fixtures = nil
    }

    // MARK: - Encryption

    func testEncryptedContentsRoundTrip() async throws {
        try await assertRoundTrip(format: "7z", name: "secret.7z", password: "hunter2")
    }

    func testEncryptedHeaderRoundTrips() async throws {
        let archive = try await assertRoundTrip(
            format: "7z", name: "header.7z",
            password: "hunter2", encryptsHeader: true)
        XCTAssertTrue(archive.hasEncryptedHeader)
    }

    /// Folders in an encrypted archive are not encrypted themselves, so a
    /// selection of them alone needs no password.
    func testWhichEntriesNeedAPassword() async throws {
        let url = fixtures.path("contents.7z")
        try await Archive.create(at: url, from: [fixtures.tree], format: "7z", password: "hunter2")
        let archive = try await Archive.open(url)
        XCTAssertTrue(archive.hasEncryptedEntries)
        XCTAssertTrue(archive.hasEncryptedEntries(at: nil))
        XCTAssertFalse(archive.hasEncryptedEntries(at: []))
        XCTAssertFalse(archive.hasEncryptedEntries(at: [archive.entries.count + 5]))
        let answers = archive.entries.indices.map { archive.hasEncryptedEntries(at: [$0]) }
        XCTAssertEqual(answers, archive.entries.map(\.isEncrypted))
        XCTAssertEqual(Set(answers), [true, false], "the archive has both kinds")

        let plainURL = fixtures.path("plain.7z")
        try await Archive.create(at: plainURL, from: [fixtures.tree], format: "7z")
        let plain = try await Archive.open(plainURL)
        XCTAssertFalse(plain.hasEncryptedEntries)
        XCTAssertFalse(plain.hasEncryptedEntries(at: [0]))
    }

    /// With an encrypted header the entry list is unreadable, so opening is
    /// where it fails — not extraction.
    func testEncryptedHeaderCannotEvenBeOpenedWithoutAPassword() async throws {
        let url = fixtures.path("locked.7z")
        try await Archive.create(
            at: url, from: [fixtures.tree], format: "7z",
            password: "hunter2", encryptsHeader: true)

        await assertFails(.passwordRequired) { _ = try await Archive.open(url) }
    }

    func testWrongPasswordIsReportedAsSuch() async throws {
        let url = fixtures.path("locked2.7z")
        try await Archive.create(
            at: url, from: [fixtures.tree], format: "7z",
            password: "hunter2", encryptsHeader: true)

        await assertFails(.passwordWrong) { _ = try await Archive.open(url, password: { "wrong" }) }
    }

    /// Without header encryption the list is readable, so the wrong password
    /// is only discovered when the data is decoded.
    func testWrongPasswordOnContentsFailsDuringExtraction() async throws {
        let url = fixtures.path("locked3.7z")
        try await Archive.create(at: url, from: [fixtures.tree], format: "7z", password: "hunter2")

        let archive = try await Archive.open(url)
        XCTAssertFalse(archive.entries.isEmpty, "the entry list should be readable")
        XCTAssertTrue(archive.entries.contains { $0.isEncrypted })

        await assertFails(.passwordWrong) {
            _ = try await archive.extract(to: self.fixtures.path("nope"), password: { "wrong" })
        }
    }

    // MARK: - Helpers

    @discardableResult
    private func assertRoundTrip(
        format: String?, name: String,
        password: String? = nil,
        encryptsHeader: Bool = false,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws -> Archive {
        let archiveURL = fixtures.path(name)
        let created = try await Archive.create(
            at: archiveURL, from: [fixtures.tree],
            format: format, password: password,
            encryptsHeader: encryptsHeader)
        XCTAssertGreaterThan(created.archiveSize, 0, "nothing was written", file: file, line: line)
        XCTAssertTrue(created.entryErrors.isEmpty, "\(created.entryErrors)", file: file, line: line)

        // Spelled out: Swift 6's checker crashes on `password.map { p in { p } }`.
        var provider: PasswordProvider?
        if let password { provider = { password } }
        let archive = try await Archive.open(archiveURL, password: provider)

        let destination = fixtures.path("out-\(name)")
        let outcome = try await archive.extract(to: destination, password: provider)
        XCTAssertTrue(outcome.entryErrors.isEmpty, "\(outcome.entryErrors)", file: file, line: line)

        let problems = Fixtures.differences(
            between: fixtures.tree,
            and: destination.appendingPathComponent("tree"))
        XCTAssertEqual(problems, [], file: file, line: line)
        return archive
    }

    private func assertFails(
        _ expected: SZKError.Code,
        file: StaticString = #filePath, line: UInt = #line,
        _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            XCTFail("expected \(expected), but it succeeded", file: file, line: line)
        } catch {
            XCTAssertEqual(error.sevenZipCode, expected, "got \(error)", file: file, line: line)
        }
    }

    // MARK: - Zip encryption and wrong passwords

    func testAZipIsEncryptedWithAESUnlessAskedOtherwise() async throws {
        for (encryption, name) in [(ZipEncryption.aes256, "AES"), (.zipCrypto, "ZipCrypto")] {
            let url = fixtures.path("\(name).zip")
            try await Archive.create(
                at: url, from: [fixtures.tree], format: "zip", password: "secret", zipEncryption: encryption)
            // Compression method 99 in a local header is WinZip's AES.
            let bytes = try Data(contentsOf: url)
            let usesAES = bytes.range(of: Data([0x01, 0x99, 0x07, 0x00])) != nil
            XCTAssertEqual(usesAES, encryption == .aes256, name)
            let outcome = try await Archive.open(url).test(password: { "secret" })
            XCTAssertTrue(outcome.entryErrors.isEmpty, name)
        }
    }

    func testAZipRefusesAPasswordItCannotStore() async throws {
        do {
            try await Archive.create(
                at: fixtures.path("accent.zip"), from: [fixtures.tree], format: "zip", password: "sécret")
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error.sevenZipCode, .passwordUnsupported)
        }
    }

    /// The new entry would otherwise be locked with a password nobody meant.
    func testAddingWithAMistypedPasswordIsRefused() async throws {
        let url = fixtures.path("locked.7z")
        try await Archive.create(at: url, from: [fixtures.tree], password: "right")
        let archive = try await Archive.open(url)
        let file = fixtures.tree.appending(component: "hello.txt")
        do {
            _ = try await archive.writeAdding(
                [file], inFolder: "new", onlyIfNewer: false, to: fixtures.path("wrong.7z"), password: "wrogn")
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error.sevenZipCode, .passwordWrong)
        }
        _ = try await archive.writeAdding(
            [file], inFolder: "new", onlyIfNewer: false, to: fixtures.path("good.7z"), password: "right")
    }
}
