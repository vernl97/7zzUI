//
//  JobQueue+ForegroundingTests.swift
//  7zzUITests
//
//  When the queue asks the app to come forward at task start.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
final class JobQueueForegroundingTests: XCTestCase {
    private var fixtures: Fixtures!
    private var preferences: Preferences!
    private var queue: JobQueue!
    private var suiteName: String!
    private var suite: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try Fixtures()
        suiteName = "7zzUITests-\(UUID().uuidString)"
        suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        preferences = Preferences(defaults: suite)
        preferences.revealWhenDone = false
        queue = JobQueue(preferences: preferences)
    }

    override func tearDown() async throws {
        fixtures?.destroy()
        fixtures = nil
        if let suiteName {
            suite?.removePersistentDomain(forName: suiteName)
            UserDefaults.standard.removeSuite(named: suiteName)
        }
        suite = nil
        queue = nil
        try await super.tearDown()
    }

    func testStartingExtractionCallsActivationOnceWhenItRuns() async throws {
        let archive = try await makeArchive()
        var activated: [UUID] = []
        queue.activateForTaskStart = { activated.append($0.id) }

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first)
        XCTAssertTrue(activated.isEmpty, "enqueueing alone must not activate")
        try await finish(job)

        XCTAssertEqual(job.state, .finished, job.statusLine)
        XCTAssertEqual(activated, [job.id])
    }

    func testStartingCompressionCallsActivationOnceWhenItRuns() async throws {
        let output = fixtures.path("out/made.7z")
        try FileManager.default.createDirectory(
            at: output.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let request = CompressionRequest(
            sources: [fixtures.tree],
            output: output,
            formatName: "7z",
            profile: .fast,
            password: nil,
            encryptsHeader: false)
        var activated: [UUID] = []
        queue.activateForTaskStart = { activated.append($0.id) }

        let job = try XCTUnwrap(queue.enqueue([.compress(request)]).first)
        XCTAssertTrue(activated.isEmpty, "enqueueing alone must not activate")
        try await finish(job)

        XCTAssertEqual(job.state, .finished, job.statusLine)
        XCTAssertEqual(activated, [job.id])
    }

    func testDisabledPreferenceNeverCallsActivation() async throws {
        preferences.bringToFrontOnTaskStart = false
        let archive = try await makeArchive()
        let output = fixtures.path("out/made.7z")
        try FileManager.default.createDirectory(
            at: output.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let request = CompressionRequest(
            sources: [fixtures.tree],
            output: output,
            formatName: "7z",
            profile: .fast,
            password: nil,
            encryptsHeader: false)
        var activated: [UUID] = []
        queue.activateForTaskStart = { activated.append($0.id) }

        let jobs = queue.enqueue([.extract(archive: archive), .compress(request)])
        for job in jobs { try await finish(job) }

        XCTAssertEqual(jobs.map(\.state), [.finished, .finished])
        XCTAssertTrue(activated.isEmpty)
    }

    func testTestJobNeverCallsActivation() async throws {
        let archive = try await makeArchive()
        var activated: [UUID] = []
        queue.activateForTaskStart = { activated.append($0.id) }

        let job = try XCTUnwrap(queue.enqueue([.test(archive: archive)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished, job.statusLine)
        XCTAssertTrue(activated.isEmpty)
    }

    func testWaitingJobCancelledBeforeItStartsNeverCallsActivation() async throws {
        let firstArchive = try await makeArchive(named: "first.7z")
        let secondArchive = try await makeArchive(named: "second.7z")
        var activated: [UUID] = []
        queue.activateForTaskStart = { activated.append($0.id) }

        let jobs = queue.enqueue([.extract(archive: firstArchive), .extract(archive: secondArchive)])
        jobs[1].cancel()
        for job in jobs { try await finish(job) }

        XCTAssertEqual(jobs[0].state, .finished, jobs[0].statusLine)
        XCTAssertEqual(jobs[1].state, .cancelled)
        XCTAssertEqual(activated, [jobs[0].id])
    }

    private func makeArchive(named name: String = "source.7z") async throws -> URL {
        let box = fixtures.path("box-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
        let archive = box.appendingPathComponent(name)
        try await Archive.create(at: archive, from: [fixtures.tree])
        return archive
    }

    private func finish(_ job: Job, timeout: TimeInterval = 60) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !job.isFinished {
            if Date() > deadline {
                XCTFail("\(job.title) never finished: \(job.statusLine)")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
