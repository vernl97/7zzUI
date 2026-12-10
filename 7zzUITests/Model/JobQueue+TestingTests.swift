//
//  JobQueue+TestingTests.swift
//  7zzUITests
//
//  Testing an archive through the job queue: a healthy archive reported
//  as healthy, a damaged one reported entry by entry.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
final class JobQueueTestingTests: XCTestCase {
    private var fixtures: Fixtures!
    private var suiteName: String!
    private var suite: UserDefaults!
    private var queue: JobQueue!

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try Fixtures()
        suiteName = "7zzUITests-\(UUID().uuidString)"
        suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let preferences = Preferences(defaults: suite)
        preferences.revealWhenDone = false
        preferences.offersKeychain = false
        queue = JobQueue(preferences: preferences)
    }

    override func tearDown() async throws {
        fixtures?.destroy()
        if let suiteName {
            suite?.removePersistentDomain(forName: suiteName)
            UserDefaults.standard.removeSuite(named: suiteName)
        }
        try await super.tearDown()
    }

    // MARK: - Testing

    func testAHealthyArchiveReportsEveryFileIntact() async throws {
        let url = fixtures.path("tree.7z")
        try await Archive.create(at: url, from: [fixtures.tree])
        let job = try await run(.test(archive: url))
        let report = try XCTUnwrap(job.testReport)
        XCTAssertTrue(report.isHealthy)
        XCTAssertEqual(report.rows.first { $0.path == "tree/hello.txt" }?.checksum, "C7812AFB")
        XCTAssertTrue(job.statusLine.hasPrefix("All "), job.statusLine)
        XCTAssertTrue(report.text.contains("OK     C7812AFB  tree/hello.txt"), report.text)
    }

    func testADamagedArchiveIsAFindingNotAFailure() async throws {
        let url = fixtures.path("damaged.zip")
        try await Archive.create(at: url, from: [fixtures.tree], format: "zip", level: .store)
        var bytes = try Data(contentsOf: url)
        let range = try XCTUnwrap(bytes.range(of: Data("hello from 7zzUI".utf8)))
        bytes[range.lowerBound] ^= 0xFF
        try bytes.write(to: url)

        let job = try await run(.test(archive: url))
        XCTAssertEqual(job.state, .finished, "the test ran; the archive is what failed")
        let report = try XCTUnwrap(job.testReport)
        XCTAssertFalse(report.isHealthy)
        let damaged = try XCTUnwrap(report.rows.first { $0.path == "tree/hello.txt" })
        XCTAssertNotNil(damaged.problem)
        XCTAssertNil(report.rows.first { $0.path == "tree/sub/nested.txt" }?.problem)
        XCTAssertTrue(report.text.contains("ERROR  tree/hello.txt"), report.text)
    }

    func testTheBrowserTestsJustTheSelection() async throws {
        let url = fixtures.path("tree.zip")
        try await Archive.create(at: url, from: [fixtures.tree])
        let browser = ArchiveBrowser(url: url, preferences: Preferences(defaults: suite), queue: queue)
        await browser.open()
        let sub = try XCTUnwrap(browser.current?.tree.allNodes.first { $0.path == "tree/sub" })
        browser.selection = [sub.id]
        await browser.test()
        let report = try XCTUnwrap(browser.shownTestReport)
        XCTAssertEqual(report.rows.map(\.path), ["tree/sub/nested.txt"])
        browser.close()
    }

    // MARK: - Helpers

    private func run(_ request: JobRequest) async throws -> Job {
        let job = try XCTUnwrap(queue.enqueue([request]).first)
        let deadline = Date().addingTimeInterval(60)
        while !job.isFinished {
            if Date() > deadline {
                XCTFail("\(job.title) never finished: \(job.statusLine)")
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        return job
    }
}
