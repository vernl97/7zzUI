//
//  JobQueue+PasswordsTests.swift
//  7zzUITests
//
//  Every question a password job asks gets asked exactly once — at open
//  time for a sealed header, and again only when the answer was wrong.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
final class JobQueuePasswordsTests: XCTestCase {
    private var fixtures: Fixtures!
    private var preferences: Preferences!
    private var interaction: PasswordsStubInteraction!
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
        interaction = PasswordsStubInteraction()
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

    // MARK: - The saved password

    func testASavedPasswordGoesOnlyOnceAnotherHasWorked() async throws {
        try XCTSkipUnless(hasSignedTeamIdentifier(), "the login keychain needs a team-signed test host")
        let archive = try await makeArchive(password: "hunter2", encryptsHeader: true)
        await PasswordStore.store("old", for: archive)
        let stored = await PasswordStore.load(for: archive)
        try XCTSkipIf(stored == nil, "no keychain access in this environment")

        // Refused, and the person gives up: nothing says "old" is wrong.
        interaction.passwords = []
        try await finish(try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first))
        let afterRefusal = await PasswordStore.load(for: archive)
        XCTAssertEqual(afterRefusal, "old")

        interaction.passwords = ["hunter2"]
        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first)
        try await finish(job)
        XCTAssertEqual(job.state, .finished, job.statusLine)
        let afterSuccess = await PasswordStore.load(for: archive)
        XCTAssertNil(afterSuccess)
    }

    // MARK: - Helpers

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
private final class PasswordsStubInteraction: JobInteraction {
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
