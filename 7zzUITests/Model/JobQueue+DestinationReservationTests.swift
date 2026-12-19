//
//  JobQueue+DestinationReservationTests.swift
//  7zzUITests
//
//  Concurrent jobs reserve their chosen destinations before the engine
//  creates them, so duplicate outputs and same-named archive extractions
//  step aside to unique names.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
final class JobQueueDestinationReservationTests: XCTestCase {
    private var fixtures: Fixtures!
    private var suiteName: String!
    private var suite: UserDefaults!
    private var preferences: Preferences!
    private var monitor: PowerSourceMonitor!
    private var queue: JobQueue!

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try Fixtures()
        suiteName = "JobQueueDestinationReservationTests-\(UUID().uuidString)"
        suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        preferences = Preferences(defaults: suite)
        preferences.revealWhenDone = false
        monitor = PowerSourceMonitor(isOnBattery: { false }, observesSystem: false)
        queue = JobQueue(preferences: preferences, monitor: monitor)
    }

    override func tearDown() async throws {
        queue?.cancelAll()
        try? await Task.sleep(for: .milliseconds(20))
        fixtures?.destroy()
        fixtures = nil
        if let suiteName {
            suite?.removePersistentDomain(forName: suiteName)
            UserDefaults.standard.removeSuite(named: suiteName)
        }
        suite = nil
        queue = nil
        monitor = nil
        preferences = nil
        try await super.tearDown()
    }

    func testConcurrentDuplicateCompressionOutputsChooseDistinctDestinations() async throws {
        preferences.maxConcurrentOperations = 2
        preferences.maxConcurrentCompressions = 2
        let output = fixtures.path("out/same.7z")
        try FileManager.default.createDirectory(
            at: output.deletingLastPathComponent(), withIntermediateDirectories: true)

        let jobs = queue.enqueue([
            compress(to: output), compress(to: output),
        ])
        try await finishAll(jobs, timeout: 60)

        XCTAssertEqual(jobs.map(\.state), [.finished, .finished])
        let results = jobs.compactMap(\.resultURL)
        XCTAssertEqual(results.count, 2)
        XCTAssertNotEqual(
            JobQueue.destinationKey(results[0]), JobQueue.destinationKey(results[1]))
        for url in results {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
            let archive = try await Archive.open(url)
            XCTAssertFalse(archive.entries.isEmpty)
        }
        XCTAssertTrue(queue.reservedDestinationPaths.isEmpty)
    }

    func testConcurrentSplitCompressionOutputsChooseDistinctVolumeSets() async throws {
        preferences.maxConcurrentOperations = 2
        preferences.maxConcurrentCompressions = 2
        let output = fixtures.path("out/split.7z")
        try FileManager.default.createDirectory(
            at: output.deletingLastPathComponent(), withIntermediateDirectories: true)

        let jobs = queue.enqueue([
            compress(to: output, volumeSize: 64 * 1024),
            compress(to: output, volumeSize: 64 * 1024),
        ])
        try await finishAll(jobs, timeout: 60)

        XCTAssertEqual(jobs.map(\.state), [.finished, .finished])
        let results = jobs.compactMap(\.resultURL)
        XCTAssertEqual(results.count, 2)
        XCTAssertNotEqual(
            JobQueue.destinationKey(results[0]), JobQueue.destinationKey(results[1]))
        for url in results {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
            XCTAssertEqual(url.pathExtension, "001")
        }
        XCTAssertTrue(queue.reservedDestinationPaths.isEmpty)
    }

    func testFailedCompressionReleasesDestinationReservation() async throws {
        let output = fixtures.path("out/released.7z")
        try FileManager.default.createDirectory(
            at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let missing = fixtures.path("does-not-exist")

        let failedJob = try XCTUnwrap(
            queue.enqueue([
                .compress(
                    CompressionRequest(
                        sources: [missing], output: output, formatName: "7z",
                        profile: .fast, password: nil, encryptsHeader: false))
            ]).first)
        try await finishAll([failedJob], timeout: 30)
        XCTAssertEqual(failedJob.state, .failed)
        XCTAssertTrue(queue.reservedDestinationPaths.isEmpty)

        let nextJob = try XCTUnwrap(queue.enqueue([compress(to: output)]).first)
        try await finishAll([nextJob], timeout: 60)
        XCTAssertEqual(nextJob.state, .finished)
        XCTAssertEqual(
            nextJob.resultURL.map(JobQueue.destinationKey),
            JobQueue.destinationKey(output))
    }

    func testConcurrentSameNamedArchivesChooseDistinctExtractionDestinations() async throws {
        preferences.maxConcurrentOperations = 2
        preferences.maxConcurrentExtractions = 2
        let shared = fixtures.path("shared")
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        preferences.destinationPolicy = .fixedFolder
        preferences.fixedDestination = shared

        let firstArchive = try await makeArchive(named: "source.7z", in: "a")
        let secondArchive = try await makeArchive(named: "source.7z", in: "b")
        let jobs = queue.enqueue([
            .extract(archive: firstArchive), .extract(archive: secondArchive),
        ])
        try await finishAll(jobs, timeout: 60)

        XCTAssertEqual(jobs.map(\.state), [.finished, .finished])
        let results = jobs.compactMap(\.resultURL)
        XCTAssertEqual(results.count, 2)
        XCTAssertNotEqual(
            JobQueue.destinationKey(results[0]), JobQueue.destinationKey(results[1]))
        for url in results {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
            let direct = url.appendingPathComponent("hello.txt")
            let nested = url.appendingPathComponent("tree/hello.txt")
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: direct.path)
                    || FileManager.default.fileExists(atPath: nested.path),
                "missing extracted contents at \(url.path)")
        }
        XCTAssertTrue(queue.reservedDestinationPaths.isEmpty)
    }

    // MARK: - Helpers

    private func compress(to output: URL, volumeSize: UInt64 = 0) -> JobRequest {
        .compress(
            CompressionRequest(
                sources: [fixtures.tree], output: output, formatName: "7z",
                profile: .fast, password: nil, encryptsHeader: false,
                volumeSize: volumeSize))
    }

    private func makeArchive(named name: String, in folder: String) async throws -> URL {
        let directory = fixtures.path(folder)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let archive = directory.appendingPathComponent(name)
        try await Archive.create(at: archive, from: [fixtures.tree])
        return archive
    }

    private func finishAll(_ jobs: [Job], timeout: TimeInterval) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while jobs.contains(where: { !$0.isFinished }) {
            if Date() > deadline {
                XCTFail("jobs did not finish: \(jobs.map(\.statusLine))")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
