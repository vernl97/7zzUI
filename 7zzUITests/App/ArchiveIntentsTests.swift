//
//  ArchiveIntentsTests.swift
//  7zzUITests
//
//  The Shortcuts extraction passes on a downloaded archive's quarantine.
//

import AppIntents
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
}
