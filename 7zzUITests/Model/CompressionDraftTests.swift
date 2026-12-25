//
//  CompressionDraftTests.swift
//  7zzUITests
//
//  The compression draft: which formats are offered for a selection,
//  and how changing the format renames and clears the output.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
final class CompressionDraftTests: XCTestCase {
    private var fixtures: Fixtures!

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try Fixtures()
    }

    override func tearDown() async throws {
        fixtures?.destroy()
        fixtures = nil
        try await super.tearDown()
    }

    /// gzip, bzip2 and xz hold exactly one member; the engine answers
    /// `SZKErrorUnsupported` for a folder, so they are not offered for one.
    func testSingleMemberFormatsAreOnlyOfferedForASingleFile() {
        let file = fixtures.tree.appendingPathComponent("hello.txt")
        XCTAssertTrue(CompressionDraft.formats(for: [file]).contains("gzip"))
        XCTAssertFalse(CompressionDraft.formats(for: [fixtures.tree]).contains("gzip"))
        XCTAssertFalse(CompressionDraft.formats(for: [fixtures.tree]).contains("xz"))
    }

    func testEveryOfferedFormatIsOneTheEngineCanActuallyWrite() {
        let writable = Set(SevenZip.writableFormats.map(\.name))
        for name in CompressionDraft.formats(for: [fixtures.tree]) {
            XCTAssertTrue(writable.contains(name), "\(name) is not writable")
        }
        // The roadmap's standing limit, checked from the UI's side too.
        XCTAssertFalse(CompressionDraft.formats(for: [fixtures.tree]).contains("zstd"))
    }

    func testChangingTheFormatRenamesTheOutput() async {
        let draft = await CompressionDraft.make(sources: [fixtures.tree], preferences: Preferences())
        draft.formatName = "zip"
        draft.formatChanged()
        XCTAssertEqual(draft.output.pathExtension, "zip")
        XCTAssertEqual(ArchiveNaming.stem(of: draft.output), "tree")
    }

    /// A `.tar` packed with gzip is a `.tar.gz`; `archive.gz` hides the tar.
    func testSingleFileFormatsKeepTheWholeFileName() async throws {
        let tar = fixtures.path("site.tar")
        try Data("x".utf8).write(to: tar)
        let draft = await CompressionDraft.make(sources: [tar], preferences: Preferences())
        for (format, name) in [("gzip", "site.tar.gz"), ("7z", "site.7z"), ("xz", "site.tar.xz")] {
            draft.formatName = format
            draft.formatChanged()
            await draft.naming?.value
            XCTAssertEqual(draft.output.lastPathComponent, name)
        }
    }

    func testATypedNameSurvivesAFormatChange() async {
        let draft = await CompressionDraft.make(sources: [fixtures.tree], preferences: Preferences())
        draft.output = fixtures.path("holiday.7z")
        draft.formatName = "zip"
        draft.formatChanged()
        XCTAssertEqual(draft.output.lastPathComponent, "holiday.zip")
    }

    /// The number only stepped round a `tree.7z` that was already there.
    func testChangingTheFormatDropsANumberTheNewNameDoesNotNeed() async throws {
        try Data().write(to: fixtures.path("tree.7z"))
        let draft = await CompressionDraft.make(sources: [fixtures.tree], preferences: Preferences())
        draft.formatName = "7z"
        draft.formatChanged()
        await draft.naming?.value
        XCTAssertEqual(draft.output.lastPathComponent, "tree 2.7z")
        draft.formatName = "zip"
        draft.formatChanged()
        await draft.naming?.value
        XCTAssertEqual(draft.output.lastPathComponent, "tree.zip")
    }

    func testAFormatWithoutMethodsStillAnswersThePicker() async {
        let draft = await CompressionDraft.make(sources: [fixtures.tree], preferences: Preferences())
        draft.formatName = "tar"
        XCTAssertTrue(draft.availableMethods.isEmpty)
        XCTAssertEqual(draft.selectedMethod, .copy)
    }

    func testOnly7zAndZipTakeAPassword() async {
        let draft = await CompressionDraft.make(sources: [fixtures.tree], preferences: Preferences())
        draft.formatName = "7z"
        XCTAssertTrue(draft.supportsPassword)
        XCTAssertTrue(draft.supportsHeaderEncryption)
        draft.formatName = "zip"
        XCTAssertTrue(draft.supportsPassword)
        XCTAssertFalse(draft.supportsHeaderEncryption, "only 7z hides the entry list")
        draft.formatName = "tar"
        XCTAssertFalse(draft.supportsPassword)
    }

    /// Switching away from 7z must not leave a header-encryption flag behind
    /// for a format that cannot honour it.
    func testChangingFormatClearsSettingsTheNewFormatCannotHonour() async {
        let draft = await CompressionDraft.make(sources: [fixtures.tree], preferences: Preferences())
        draft.formatName = "7z"
        draft.password = "secret"
        draft.encryptsHeader = true
        draft.formatName = "tar"
        draft.formatChanged()
        XCTAssertTrue(draft.password.isEmpty)
        XCTAssertFalse(draft.encryptsHeader)
        XCTAssertNil(draft.request.password)
    }

    /// Remembering is opt-in, and only means something when there is a
    /// password to save in a format that takes one.
    func testRememberingAPasswordNeedsAPasswordAndAPasswordFormat() async {
        let draft = await CompressionDraft.make(sources: [fixtures.tree], preferences: Preferences())
        draft.formatName = "7z"
        draft.password = "secret"
        XCTAssertFalse(draft.request.remembersPassword, "not asked for")

        draft.rememberPassword = true
        XCTAssertTrue(draft.request.remembersPassword)

        draft.password = ""
        XCTAssertFalse(draft.request.remembersPassword, "nothing to remember")
    }

    /// A format that cannot take a password must not leave the Keychain
    /// opt-in set for the next one that can.
    func testChangingToAFormatWithoutPasswordsClearsRememberPassword() async {
        let draft = await CompressionDraft.make(sources: [fixtures.tree], preferences: Preferences())
        draft.formatName = "7z"
        draft.password = "secret"
        draft.rememberPassword = true
        draft.formatName = "tar"
        draft.formatChanged()
        XCTAssertTrue(draft.password.isEmpty)
        XCTAssertFalse(draft.rememberPassword)
        XCTAssertFalse(draft.request.remembersPassword)
    }

    func testASingleSelectionIsNamedAfterItself() async {
        let draft = await CompressionDraft.make(sources: [fixtures.tree], preferences: Preferences())
        XCTAssertEqual(ArchiveNaming.stem(of: draft.output), "tree")
    }

    func testAMultipleSelectionIsCalledArchive() async {
        let sources = [
            fixtures.tree.appendingPathComponent("hello.txt"),
            fixtures.tree.appendingPathComponent("blob.bin"),
        ]
        let draft = await CompressionDraft.make(sources: sources, preferences: Preferences())
        XCTAssertEqual(ArchiveNaming.stem(of: draft.output), "Archive")
        XCTAssertEqual(
            draft.output.deletingLastPathComponent().path(percentEncoded: false),
            fixtures.tree.path(percentEncoded: false) + "/")
    }

    func testABareNameGetsTheFormatsExtension() async {
        let draft = await CompressionDraft.make(sources: [fixtures.tree], preferences: Preferences())
        draft.formatName = "7z"
        XCTAssertEqual(draft.completedFileName("backup"), "backup.7z")
        XCTAssertEqual(draft.completedFileName("backup.7z"), "backup.7z")
        XCTAssertEqual(draft.completedFileName("v1.2"), "v1.2.7z")
    }

    /// Replacing was confirmed for the name as typed, not for the completed one.
    func testACompletedNameNeverReplacesAFile() async {
        let draft = await CompressionDraft.make(sources: [fixtures.tree], preferences: Preferences())
        draft.formatName = "7z"
        draft.accept(fixtures.path("backup"), exists: true)
        XCTAssertEqual(draft.output.lastPathComponent, "backup.7z")
        XCTAssertFalse(draft.replacesExisting)
        draft.accept(fixtures.path("backup.7z"), exists: true)
        XCTAssertTrue(draft.replacesExisting)
    }

    func testAMistypedPasswordOrVolumeSizeIsAProblem() async {
        let draft = await CompressionDraft.make(sources: [fixtures.tree], preferences: Preferences())
        draft.formatName = "zip"
        XCTAssertNil(draft.problem)
        draft.password = "secret"
        XCTAssertNotNil(draft.problem, "not confirmed yet")
        draft.passwordConfirmation = "secret"
        XCTAssertNil(draft.problem)
        draft.password = "sécret"
        draft.showsPassword = true
        XCTAssertNotNil(draft.problem, "zip cannot take an accent")
        draft.formatName = "7z"
        XCTAssertNil(draft.problem)
        draft.hasInvalidVolumeSize = true
        XCTAssertNotNil(draft.problem)
    }

    /// The panel's answer may come while a free name is still looked for.
    func testAnAcceptedNameIsNotNumbered() async throws {
        try Data().write(to: fixtures.path("tree.zip"))
        let draft = await CompressionDraft.make(sources: [fixtures.tree], preferences: Preferences())
        draft.formatName = "zip"
        draft.formatChanged()
        draft.accept(fixtures.path("tree.zip"), exists: true)
        await draft.naming?.value
        XCTAssertEqual(draft.output.lastPathComponent, "tree.zip")
        XCTAssertTrue(draft.replacesExisting)
    }

    func testAFormatTheSelectionCannotTakeIsNotUsed() async {
        let folder = await CompressionDraft.make(sources: [fixtures.tree], preferences: Preferences(), format: "gzip")
        XCTAssertNotEqual(folder.formatName, "gzip")
        let file = await CompressionDraft.make(
            sources: [fixtures.tree.appendingPathComponent("hello.txt")], preferences: Preferences(), format: "gzip")
        XCTAssertEqual(file.output.lastPathComponent, "hello.txt.gz")
    }
}
