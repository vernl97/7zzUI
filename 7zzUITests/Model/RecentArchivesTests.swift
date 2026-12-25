//
//  RecentArchivesTests.swift
//  7zzUITests
//
//  The recents list: one entry per archive, newest first, capped, and
//  remembered across launches -- all in a suite of its own.
//

import XCTest

@testable import _7zzUI

@MainActor
final class RecentArchivesTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "RecentArchivesTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDown() async throws {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
            UserDefaults.standard.removeSuite(named: suiteName)
        }
        defaults = nil
        suiteName = nil
        try await super.tearDown()
    }

    private func archive(_ name: String) -> URL {
        URL(filePath: "/tmp/7zzUI-recents/\(name)")
    }

    // MARK: - Order and deduplication

    func testRecordingAnArchiveAlreadyListedMovesItToTheTop() {
        let recents = RecentArchives(defaults: defaults)
        let first = archive("first.7z")
        let second = archive("second.zip")

        recents.record(first)
        recents.record(second)
        recents.record(first)

        XCTAssertEqual(recents.entries.map(\.path), [first.path, second.path])
        XCTAssertEqual(recents.entries.map(\.name), ["first.7z", "second.zip"])
    }

    func testPathsAreStandardizedBeforeComparing() {
        let recents = RecentArchives(defaults: defaults)
        recents.record(URL(filePath: "/tmp/7zzUI-recents/one/../same.7z"))
        recents.record(URL(filePath: "/tmp/7zzUI-recents/same.7z"))

        XCTAssertEqual(recents.entries.count, 1)
        XCTAssertEqual(recents.entries.first?.path, "/tmp/7zzUI-recents/same.7z")
    }

    func testNewestEntryComesFirst() {
        let recents = RecentArchives(defaults: defaults)
        for name in ["a.7z", "b.7z", "c.7z"] {
            recents.record(archive(name))
        }

        XCTAssertEqual(recents.entries.map(\.name), ["c.7z", "b.7z", "a.7z"])
    }

    // MARK: - Limit

    func testTheListKeepsTheTenNewestEntries() {
        let recents = RecentArchives(defaults: defaults)
        for index in 0..<12 {
            recents.record(archive("\(index).7z"))
        }

        XCTAssertEqual(recents.entries.count, 10)
        XCTAssertEqual(recents.entries.first?.name, "11.7z")
        XCTAssertEqual(recents.entries.last?.name, "2.7z")
    }

    // MARK: - Persistence

    func testEntriesSurviveANewInstance() throws {
        let recents = RecentArchives(defaults: defaults)
        recents.record(archive("kept.7z"))
        recents.record(archive("kept-too.tar.gz"))

        let reopened = RecentArchives(defaults: defaults)

        XCTAssertEqual(reopened.entries, recents.entries)
        XCTAssertEqual(reopened.entries.count, 2)
    }

    func testClearEmptiesTheStoredList() {
        let recents = RecentArchives(defaults: defaults)
        recents.record(archive("gone.7z"))
        recents.clear()

        XCTAssertTrue(recents.entries.isEmpty)
        XCTAssertTrue(RecentArchives(defaults: defaults).entries.isEmpty)
    }

    func testFilesOpenedTogetherAreRecordedAsIfInTurn() async throws {
        let batch = RecentArchives(defaults: defaults)
        await batch.record((0..<14).map { URL(filePath: "/tmp/batch-\($0).7z") }).value
        XCTAssertEqual(batch.entries.map(\.name), (4..<14).reversed().map { "batch-\($0).7z" })
        await batch.record([URL(filePath: "/tmp/batch-5.7z"), URL(filePath: "/tmp/new.7z")]).value
        XCTAssertEqual(batch.entries.prefix(3).map(\.name), ["new.7z", "batch-5.7z", "batch-13.7z"])
        XCTAssertEqual(batch.entries.count, RecentArchives.limit)
        XCTAssertEqual(RecentArchives(defaults: defaults).entries.map(\.path), batch.entries.map(\.path))
    }
}
