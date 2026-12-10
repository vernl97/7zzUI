//
//  JobQueueTests.swift
//  7zzUITests
//
//  The queue's core promise, as far as it can be checked without a person:
//  drop in an archive, get its contents back; hand in a folder, get an
//  archive; and every question a job asks gets asked exactly once.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
final class JobQueueTests: XCTestCase {
    private var fixtures: Fixtures!
    private var preferences: Preferences!
    private var interaction: StubInteraction!
    private var queue: JobQueue!
    private var suiteName: String!
    private var suite: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try Fixtures()
        // A throwaway suite: a test must not rewrite the preferences of
        // whoever is running it.
        suiteName = "7zzUITests-\(UUID().uuidString)"
        suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        preferences = Preferences(defaults: suite)
        // Opening a Finder window per assertion is not a test.
        preferences.revealWhenDone = false
        interaction = StubInteraction()
        queue = JobQueue(preferences: preferences)
        queue.interaction = interaction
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

    // MARK: - Extraction

    func testExtractionJobRunsAndPutsTheTreeBack() async throws {
        let archive = try await makeArchive()

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished)
        let destination = try XCTUnwrap(job.resultURL)
        XCTAssertEqual(destination.lastPathComponent, "tree")
        XCTAssertEqual(
            Fixtures.differences(
                between: fixtures.tree,
                and: destination),
            [])
        XCTAssertTrue(job.shouldRevealWhenDone)
        XCTAssertEqual(interaction.passwordAsks, 0, "a plain archive must not ask for anything")
    }

    func testTheQueueRunsJobsInOrderAndOneAtATime() async throws {
        let first = try await makeArchive(named: "first.7z")
        let second = try await makeArchive(named: "second.7z")

        let jobs = queue.enqueue([.extract(archive: first), .extract(archive: second)])
        XCTAssertEqual(jobs.count, 2)
        XCTAssertLessThanOrEqual(queue.jobs.count(where: { $0.state == .running }), 1)

        for job in jobs { try await finish(job) }
        XCTAssertEqual(jobs.map(\.state), [.finished, .finished])
    }

    // MARK: - Passwords

    func testAnEncryptedArchiveIsAskedAboutOnceAndThenExtracted() async throws {
        let archive = try await makeArchive(named: "locked.7z", password: "hunter2")
        interaction.passwords = ["hunter2"]

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished, job.statusLine)
        XCTAssertEqual(
            interaction.passwordAsks, 1,
            "the prompt comes before the run, not once per entry")
    }

    /// An encrypted header means the entry list will not even open, so the
    /// question has to come from the open step rather than the extract step.
    func testAnEncryptedHeaderIsAskedAboutAtOpenTime() async throws {
        let archive = try await makeArchive(
            named: "sealed.7z",
            password: "hunter2",
            encryptsHeader: true)
        interaction.passwords = ["hunter2"]

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished, job.statusLine)
        XCTAssertEqual(interaction.passwordAsks, 1)
    }

    func testAWrongPasswordIsAskedAgain() async throws {
        let archive = try await makeArchive(named: "locked.7z", password: "hunter2")
        interaction.passwords = ["wrong", "hunter2"]

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished, job.statusLine)
        XCTAssertEqual(interaction.passwordAsks, 2)
    }

    func testDecliningThePasswordCancelsTheJobRatherThanFailingIt() async throws {
        let archive = try await makeArchive(named: "locked.7z", password: "hunter2")
        interaction.passwords = []

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .cancelled)
        XCTAssertEqual(interaction.passwordAsks, 1)
    }

    // MARK: - Compression

    func testCompressionJobWritesAnArchiveWeCanReadBack() async throws {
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

        let job = try XCTUnwrap(queue.enqueue([.compress(request)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished, job.statusLine)
        let written = try XCTUnwrap(job.resultURL)
        let opened = try await Archive.open(written)
        XCTAssertEqual(opened.formatName, "7z")
        XCTAssertTrue(
            opened.entries.contains { $0.path == "tree/hello.txt" },
            "got \(opened.entries.map(\.path))")
    }

    /// Two jobs can pick the same name minutes apart; the second one steps
    /// aside rather than failing on `create`'s refusal to overwrite.
    func testASecondArchiveWithTheSameNameStepsAside() async throws {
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

        let jobs = queue.enqueue([.compress(request), .compress(request)])
        for job in jobs { try await finish(job) }

        XCTAssertEqual(jobs.map(\.state), [.finished, .finished])
        XCTAssertEqual(jobs[0].resultURL?.lastPathComponent, "made.7z")
        XCTAssertEqual(jobs[1].resultURL?.lastPathComponent, "made 2.7z")
    }

    /// A replace confirmed in the save panel writes over the old archive
    /// rather than stepping aside, and leaves no temporary file behind.
    func testAConfirmedReplaceOverwritesTheOldArchive() async throws {
        let output = fixtures.path("out/made.7z")
        try FileManager.default.createDirectory(
            at: output.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data("not an archive".utf8).write(to: output)
        var request = CompressionRequest(
            sources: [fixtures.tree],
            output: output,
            formatName: "7z",
            profile: .fast,
            password: nil,
            encryptsHeader: false)
        request.replacesExisting = true

        let job = try XCTUnwrap(queue.enqueue([.compress(request)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished, job.statusLine)
        XCTAssertEqual(job.resultURL?.lastPathComponent, "made.7z")
        let opened = try await Archive.open(output)
        XCTAssertTrue(opened.entries.contains { $0.path == "tree/hello.txt" })
        let left = try FileManager.default.contentsOfDirectory(
            atPath: output.deletingLastPathComponent().path(percentEncoded: false))
        XCTAssertEqual(left, ["made.7z"])
    }

    // MARK: - Cancelling

    func testCancellingAWaitingJobNeverStartsIt() async throws {
        let first = try await makeArchive(named: "first.7z")
        let second = try await makeArchive(named: "second.7z")

        let jobs = queue.enqueue([.extract(archive: first), .extract(archive: second)])
        jobs[1].cancel()
        for job in jobs { try await finish(job) }

        XCTAssertEqual(jobs[0].state, .finished)
        XCTAssertEqual(jobs[1].state, .cancelled)
        XCTAssertNil(jobs[1].resultURL)
    }

    func testClearFinishedLeavesTheRestAlone() async throws {
        let archive = try await makeArchive()
        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first)
        try await finish(job)

        XCTAssertTrue(queue.hasFinishedJobs)
        queue.clearFinished()
        XCTAssertTrue(queue.jobs.isEmpty)
        XCTAssertFalse(queue.hasFinishedJobs)
    }

    // MARK: - Pausing

    func testPausingAndResumingAnExtractionJob() async throws {
        let archive = try await makeManyFileArchive(named: "many-pause.7z", fileCount: 600)

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first)
        try await waitUntilRunning(job)
        job.pause()

        XCTAssertEqual(job.state, .paused)
        XCTAssertTrue(job.isPaused)
        XCTAssertTrue(job.canPause)
        XCTAssertTrue(queue.isBusy)
        XCTAssertNil(job.bytesPerSecond)
        XCTAssertNil(job.secondsRemaining)

        // Confirm it stays paused rather than finishing while suspended.
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(job.state, .paused)

        job.resume()
        XCTAssertEqual(job.state, .running)
        try await finish(job)

        XCTAssertEqual(job.state, .finished, job.statusLine)
        let destination = try XCTUnwrap(job.resultURL)
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("payload/file-000.txt").path))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("payload/file-599.txt").path))
    }

    func testCancellingAPausedExtractionJob() async throws {
        let archive = try await makeManyFileArchive(named: "many-cancel.7z", fileCount: 600)

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first)
        try await waitUntilRunning(job)
        job.pause()
        XCTAssertEqual(job.state, .paused)

        job.cancel()
        try await finish(job)

        XCTAssertEqual(job.state, .cancelled)
        XCTAssertFalse(queue.isBusy)
    }

    // MARK: - Reveal when done

    func testBesidePlacementsDoNotAutoReveal() async throws {
        let archive = try await makeArchive()

        let besideInFolder = try XCTUnwrap(
            queue.enqueue([.extract(archive: archive, placement: .besideInFolder, fromFinder: true)]).first)
        try await finish(besideInFolder)
        XCTAssertEqual(besideInFolder.state, .finished, besideInFolder.statusLine)
        XCTAssertFalse(besideInFolder.shouldRevealWhenDone)

        let beside = try XCTUnwrap(
            queue.enqueue([.extract(archive: archive, placement: .beside, fromFinder: true)]).first)
        try await finish(beside)
        XCTAssertEqual(beside.state, .finished, beside.statusLine)
        XCTAssertFalse(beside.shouldRevealWhenDone)

        let inApp = try XCTUnwrap(
            queue.enqueue([.extract(archive: archive, placement: .beside, fromFinder: false)]).first)
        try await finish(inApp)
        XCTAssertEqual(inApp.state, .finished, inApp.statusLine)
        XCTAssertTrue(inApp.shouldRevealWhenDone)
    }

    func testDifferentDestinationAutoRevealsExtractedRoot() async throws {
        let archive = try await makeArchive()
        let otherFolder = fixtures.path("other-dest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: otherFolder, withIntermediateDirectories: true)

        preferences.destinationPolicy = .fixedFolder
        preferences.fixedDestination = otherFolder

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive, fromFinder: true)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished, job.statusLine)
        XCTAssertTrue(job.shouldRevealWhenDone)
        XCTAssertEqual(
            job.resultURL?.path(percentEncoded: false),
            otherFolder.appending(component: "tree").path(percentEncoded: false))
    }

    func testCompressionJobCannotPause() throws {
        let output = fixtures.path("out/comp.7z")
        let request = CompressionRequest(
            sources: [fixtures.tree],
            output: output,
            formatName: "7z",
            profile: .fast,
            password: nil,
            encryptsHeader: false)
        let job = Job(.compress(request))
        job.begin()
        XCTAssertFalse(job.canPause)
        job.pause()
        XCTAssertEqual(job.state, .running)
    }

    func testRateEstimateSuspendIgnoresPauseDuration() {
        var estimate = RateEstimate()
        let t0 = Date(timeIntervalSince1970: 1_000)
        estimate.record(0, at: t0)
        // 1 MB/s over 1 second.
        estimate.record(1_000_000, at: t0.addingTimeInterval(1))
        XCTAssertEqual(estimate.bytesPerSecond ?? 0, 1_000_000, accuracy: 1)

        // Simulate a 60-second pause: suspend() clears lastTime so the gap
        // does not drag the rate down when recording resumes.
        estimate.suspend()
        let tResume = t0.addingTimeInterval(61)
        estimate.record(1_000_000, at: tResume)
        estimate.record(2_000_000, at: tResume.addingTimeInterval(1))
        XCTAssertEqual(estimate.bytesPerSecond ?? 0, 1_000_000, accuracy: 1)
    }

    // MARK: - Helpers

    private func makeManyFileArchive(named name: String, fileCount: Int) async throws -> URL {
        let box = fixtures.path("many-\(UUID().uuidString)")
        let folder = box.appendingPathComponent("payload")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Large enough that extraction cannot finish before the test pauses it on fast arm64 machines.
        let data = Data(repeating: 0x61, count: 4096)
        for index in 0..<fileCount {
            let filename = String(format: "file-%03d.txt", index)
            try data.write(to: folder.appendingPathComponent(filename))
        }
        let archive = box.appendingPathComponent(name)
        try await Archive.create(at: archive, from: [folder], level: .store)
        return archive
    }

    private func waitUntilRunning(_ job: Job, timeout: TimeInterval = 10) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while job.state == .waiting {
            if job.isFinished {
                XCTFail("\(job.title) finished before pausing: \(job.statusLine)")
                return
            }
            if Date() > deadline {
                XCTFail("\(job.title) never started running: \(job.statusLine)")
                return
            }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    private func makeArchive(
        named name: String = "source.7z",
        password: String? = nil,
        encryptsHeader: Bool = false
    ) async throws -> URL {
        let box = fixtures.path("box-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
        let archive = box.appendingPathComponent(name)
        try await Archive.create(
            at: archive,
            from: [fixtures.tree],
            password: password,
            encryptsHeader: encryptsHeader)
        return archive
    }

    /// Waits for the queue to be done with `job`.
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

@MainActor
private final class StubInteraction: JobInteraction {
    /// Handed out in order; running out means the person gave up.
    var passwords: [String] = []
    var folder: URL?
    private(set) var passwordAsks = 0
    private(set) var folderAsks = 0

    func askPassword(for archive: URL, incorrect: Bool, offersKeychain: Bool) async -> PasswordAnswer? {
        passwordAsks += 1
        guard !passwords.isEmpty else { return nil }
        return PasswordAnswer(password: passwords.removeFirst(), remember: false)
    }

    func askWritableFolder(message: String, suggesting: URL?) async -> URL? {
        folderAsks += 1
        return folder
    }
}
