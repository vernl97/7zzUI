//
//  ArchiveIntentsTests.swift
//  7zzUITests
//
//  The Shortcuts extraction passes on a downloaded archive's quarantine.
//

import AppIntents
import SevenZipCore
import XCTest

@testable import _7zzUI

final class ArchiveIntentsTests: XCTestCase {
    private var fixtures: Fixtures!
    private var archive: URL!
    private let event = "11111111-2222-3333-4444-555555555555"

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try Fixtures()
        archive = fixtures.path("download.7z")
        try await Archive.create(at: archive, from: [fixtures.tree])
        var values = URLResourceValues()
        values.quarantineProperties = [
            "LSQuarantineAgentName": "Safari",
            "LSQuarantineType": "LSQuarantineTypeWebDownload",
            "LSQuarantineEventIdentifier": event,
        ]
        try archive.setResourceValues(values)
    }

    override func tearDown() async throws {
        fixtures?.destroy()
        fixtures = nil
        archive = nil
        try await super.tearDown()
    }

    func testExtractedFilesInheritQuarantine() async throws {
        let files = try await extract(inheritsQuarantine: true)

        XCTAssertFalse(files.isEmpty)
        for file in files { XCTAssertEqual(eventIdentifier(of: file), event, file.lastPathComponent) }
    }

    func testInheritanceCanBeTurnedOff() async throws {
        let files = try await extract(inheritsQuarantine: false)

        XCTAssertFalse(files.isEmpty)
        for file in files { XCTAssertNotEqual(eventIdentifier(of: file), event, file.lastPathComponent) }
    }

    // MARK: - Temporary files

    func testExtractingLeavesOnlyTheResultBehind() async throws {
        _ = try await extract(inheritsQuarantine: false)

        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: fixtures.path("scratch").path), ["Extracted"],
            "the copy of the archive goes once it is read")
    }

    func testAFailedRunTakesItsFolderWithIt() async throws {
        var folder: URL?
        do {
            try await IntentScratch.run { scratch in
                folder = scratch
                throw CancellationError()
            }
            XCTFail("the error must come through")
        } catch is CancellationError {}

        let scratch = try XCTUnwrap(folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.path))
    }

    func testSweepDeletesOldRunsAndKeepsRecentOnes() throws {
        let root = fixtures.path("Intents")
        let old = root.appending(component: "old")
        let recent = root.appending(component: "recent")
        for folder in [old, recent] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try FileManager.default.setAttributes(
            [.creationDate: Date.now.addingTimeInterval(-3 * 24 * 60 * 60)], ofItemAtPath: old.path)

        IntentScratch.sweep(in: root)

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["recent"])
    }

    private func extract(inheritsQuarantine: Bool) async throws -> [URL] {
        let scratch = fixtures.path("scratch")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let destination = try await IntentScratch.extract(
            IntentFile(fileURL: archive), in: scratch,
            inheritsQuarantine: inheritsQuarantine, threadLimit: nil)
        return IntentScratch.files(in: destination)
    }

    private func eventIdentifier(of url: URL) -> String? {
        Quarantine.properties(of: url)?.raw["LSQuarantineEventIdentifier"] as? String
    }

    func testADamagedArchiveIsAnAnswerNotAnError() async throws {
        let url = fixtures.path("test-me.7z")
        try await Archive.create(at: url, from: [fixtures.tree], format: "7z", level: .store)
        let whole = try await IntentScratch.isIntact(url, threadLimit: nil)
        XCTAssertTrue(whole)

        var bytes = try Data(contentsOf: url)
        for offset in 2048..<3072 { bytes[offset] = ~bytes[offset] }
        try bytes.write(to: url)
        let damaged = try await IntentScratch.isIntact(url, threadLimit: nil)
        XCTAssertFalse(damaged)
    }

    // MARK: - Reading in place

    func testAnArchiveHandedOverAsAFileIsReadWhereItIs() throws {
        let scratch = fixtures.path("scratch")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        XCTAssertEqual(try IntentScratch.source(for: IntentFile(fileURL: archive), in: scratch), archive)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: scratch.path).isEmpty)

        let data = IntentFile(data: try Data(contentsOf: archive), filename: "sent.7z")
        let copy = try IntentScratch.source(for: data, in: scratch)
        XCTAssertEqual(copy.lastPathComponent, "sent.7z")
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: archive))
    }

    // MARK: - Preferences

    @MainActor
    func testIntentsGoByTheAppsPreferences() throws {
        let suite = "ArchiveIntentsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var read = IntentPreferences(defaults: defaults)
        XCTAssertNil(read.threadLimit)
        XCTAssertEqual(read.exclusions, Preferences.defaultExcludedNames)
        XCTAssertTrue(read.inheritsQuarantine)
        XCTAssertNil(defaults.persistentDomain(forName: suite)?.keys.first, "reading writes nothing")

        let preferences = Preferences(defaults: defaults)
        preferences.maxThreadsPerOperation = 1
        preferences.excludedNames = ["*.tmp"]
        preferences.inheritsQuarantineFromDownloads = false
        read = IntentPreferences(defaults: defaults)
        XCTAssertEqual(read.threadLimit, 1)
        XCTAssertEqual(read.exclusions, ["*.tmp"])
        XCTAssertFalse(read.inheritsQuarantine)

        preferences.excludesSystemFiles = false
        defaults.set(100_000, forKey: "MaxThreadsPerOperation")
        read = IntentPreferences(defaults: defaults)
        XCTAssertEqual(read.exclusions, [])
        XCTAssertEqual(read.threadLimit, Preferences.maxThreadsPerOperationLimit)
    }
}
