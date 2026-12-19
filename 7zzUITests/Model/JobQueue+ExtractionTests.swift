//
//  JobQueue+ExtractionTests.swift
//  7zzUITests
//
//  Queue-level wiring for "Always extract in a subfolder".
//

import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
final class JobQueueExtractionTests: XCTestCase {
    private var fixtures: Fixtures!
    private var preferences: Preferences!
    private var interaction: ExtractionStubInteraction!
    private var queue: JobQueue!
    private var suiteName: String!
    private var suite: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try Fixtures()
        suiteName = "JobQueueExtractionTests-\(UUID().uuidString)"
        suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        preferences = Preferences(defaults: suite)
        preferences.revealWhenDone = false
        interaction = ExtractionStubInteraction()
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

    func testDefaultOffExtractsSingleRootArchiveWithoutWrapper() async throws {
        let archive = try await makeArchive()

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished)
        let destination = try XCTUnwrap(job.resultURL)
        XCTAssertEqual(
            path(destination),
            path(archive.deletingLastPathComponent().appendingPathComponent("tree")))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: archive.deletingLastPathComponent().appendingPathComponent("source").path))
    }

    func testPreferenceOnWrapsSingleRootFolderArchive() async throws {
        let archive = try await makeArchive()
        preferences.alwaysExtractsIntoSubfolder = true

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished)
        let box = archive.deletingLastPathComponent()
        let destination = try XCTUnwrap(job.resultURL)
        XCTAssertEqual(path(destination), path(box.appendingPathComponent("source")))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("tree/hello.txt").path))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("source").path),
            "the wrapper must be created exactly once")
    }

    func testPreferenceOnWrapsExplicitBesidePlacement() async throws {
        let archive = try await makeArchive()
        preferences.alwaysExtractsIntoSubfolder = true

        let job = try XCTUnwrap(
            queue.enqueue([.extract(archive: archive, placement: .beside)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished)
        let box = archive.deletingLastPathComponent()
        XCTAssertEqual(path(job.resultURL), path(box.appendingPathComponent("source")))
        XCTAssertEqual(path(job.destinationFolder), path(box))
    }

    func testBesideInFolderWrapsOnceWhenPreferenceIsOn() async throws {
        let archive = try await makeArchive()
        preferences.alwaysExtractsIntoSubfolder = true

        let job = try XCTUnwrap(
            queue.enqueue([.extract(archive: archive, placement: .besideInFolder)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished)
        let box = archive.deletingLastPathComponent()
        let destination = try XCTUnwrap(job.resultURL)
        XCTAssertEqual(path(destination), path(box.appendingPathComponent("source")))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("tree/hello.txt").path))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("source").path),
            "besideInFolder and the preference must not nest two wrappers")
    }

    func testWholeArchiveEntrySelectionHonorsPreference() async throws {
        let archive = try await makeArchive()
        preferences.alwaysExtractsIntoSubfolder = true
        let opened = try await Archive.open(archive)
        let destination = archive.deletingLastPathComponent()
        let selection = EntrySelection(
            archive: opened,
            archiveName: archive.lastPathComponent,
            indexes: nil,
            destination: destination,
            password: nil,
            title: archive.lastPathComponent)

        let job = try XCTUnwrap(queue.enqueue([.extractEntries(selection)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished)
        XCTAssertEqual(path(job.resultURL), path(destination.appendingPathComponent("source")))
    }

    // MARK: - Trashing the archive

    func testExtractingASplitArchiveTrashesEveryVolume() async throws {
        let box = fixtures.path("split")
        try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
        try await Archive.create(
            at: box.appendingPathComponent("parts.7z"), from: [fixtures.tree], volumeSize: 100 * 1024)
        let first = box.appendingPathComponent("parts.7z.001")
        let volumes = try FileManager.default.contentsOfDirectory(atPath: box.path).sorted()
        XCTAssertGreaterThan(volumes.count, 2)
        preferences.trashesArchiveAfterExtracting = true
        var trashed: [String] = []
        queue.trashItem = { trashed.append($0.lastPathComponent) }

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: first)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished, job.statusLine)
        XCTAssertEqual(trashed.sorted(), volumes)
        XCTAssertEqual(trashed.first, "parts.7z.001")
    }

    /// An archive inside another has no file of its own, but its folder is
    /// still the folder of the file that was opened.
    func testANestedArchiveKnowsWhichFolderItCameFrom() async throws {
        let archive = try await makeArchive()
        let folder = archive.deletingLastPathComponent()
        let job = Job(
            .extractEntries(
                EntrySelection(
                    archive: try await Archive.open(archive), archiveName: "inner.tar", indexes: nil,
                    destination: folder, password: nil, title: "inner.tar", archiveFolder: folder)))

        job.destinationFolder = folder
        XCTAssertFalse(job.destinationIsDifferentFromArchive)
        job.destinationFolder = fixtures.root
        XCTAssertTrue(job.destinationIsDifferentFromArchive)
    }

    // MARK: - Quarantine

    func testExtractionInheritsQuarantineFromTheArchive() async throws {
        let archive = try await makeArchive()
        let quarantine = try writeQuarantine(to: archive)

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished, job.statusLine)
        let result = try XCTUnwrap(job.resultURL)
        XCTAssertEqual(quarantineEvent(of: result), quarantineEvent(ofArchive: quarantine))
        XCTAssertEqual(
            quarantineEvent(of: result.appending(path: "hello.txt")),
            quarantineEvent(ofArchive: quarantine))
        XCTAssertEqual(
            quarantineEvent(of: result.appending(path: "sub/nested.txt")),
            quarantineEvent(ofArchive: quarantine))
    }

    func testFailedExtractionStillStampsWhatItWrote() async throws {
        let box = fixtures.path("corrupt")
        let payload = box.appendingPathComponent("payload")
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
        let good = payload.appendingPathComponent("a.txt")
        let contents = Data("a distinctive stored payload".utf8)
        try Data("good".utf8).write(to: good)
        try contents.write(to: payload.appendingPathComponent("b.txt"))
        let archive = box.appendingPathComponent("corrupt.zip")
        try await Archive.create(at: archive, from: [payload], format: "zip", level: .store)
        try FileManager.default.removeItem(at: payload)
        var bytes = try Data(contentsOf: archive)
        let stored = try XCTUnwrap(bytes.range(of: contents))
        bytes[stored.lowerBound] ^= 0xFF
        try bytes.write(to: archive)
        let quarantine = try writeQuarantine(to: archive)

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .failed)
        XCTAssertEqual(try Data(contentsOf: good), Data("good".utf8))
        XCTAssertEqual(quarantineEvent(of: good), quarantineEvent(ofArchive: quarantine))
    }

    func testQuarantineInheritanceCanBeTurnedOff() async throws {
        let archive = try await makeArchive()
        let quarantine = try writeQuarantine(to: archive)
        preferences.inheritsQuarantineFromDownloads = false

        let job = try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished, job.statusLine)
        let result = try XCTUnwrap(job.resultURL)
        XCTAssertNotEqual(quarantineEvent(of: result), quarantineEvent(ofArchive: quarantine))
        XCTAssertNotEqual(
            quarantineEvent(of: result.appending(path: "hello.txt")),
            quarantineEvent(ofArchive: quarantine))
    }

    func testBrowserSelectionInheritsQuarantineFromItsArchive() async throws {
        let archive = try await makeArchive()
        let quarantine = try writeQuarantine(to: archive)
        let opened = try await Archive.open(archive)
        let hello = try XCTUnwrap(opened.entries.first { $0.path == "tree/hello.txt" })
        let nested = try XCTUnwrap(opened.entries.first { $0.path == "tree/sub/nested.txt" })
        let destination = archive.deletingLastPathComponent().appendingPathComponent("picked")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let selection = EntrySelection(
            archive: opened,
            archiveName: archive.lastPathComponent,
            indexes: IndexSet([Int(hello.index), Int(nested.index)]),
            destination: destination,
            password: nil,
            title: "selection",
            archiveQuarantine: quarantine)

        let job = try XCTUnwrap(queue.enqueue([.extractEntries(selection)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished, job.statusLine)
        XCTAssertEqual(
            quarantineEvent(of: destination.appending(path: "hello.txt")),
            quarantineEvent(ofArchive: quarantine))
        XCTAssertEqual(
            quarantineEvent(of: destination.appending(path: "sub/nested.txt")),
            quarantineEvent(ofArchive: quarantine))
    }

    func testBrowserSelectionRespectsQuarantinePreference() async throws {
        let archive = try await makeArchive()
        let quarantine = try writeQuarantine(to: archive)
        preferences.inheritsQuarantineFromDownloads = false
        let opened = try await Archive.open(archive)
        let hello = try XCTUnwrap(opened.entries.first { $0.path == "tree/hello.txt" })
        let destination = archive.deletingLastPathComponent().appendingPathComponent("picked")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let selection = EntrySelection(
            archive: opened,
            archiveName: archive.lastPathComponent,
            indexes: IndexSet(integer: Int(hello.index)),
            destination: destination,
            password: nil,
            title: "selection",
            archiveQuarantine: quarantine)

        let job = try XCTUnwrap(queue.enqueue([.extractEntries(selection)]).first)
        try await finish(job)

        XCTAssertEqual(job.state, .finished, job.statusLine)
        XCTAssertNotEqual(
            quarantineEvent(of: destination.appending(path: "hello.txt")),
            quarantineEvent(ofArchive: quarantine))
    }

    // MARK: - Helpers

    private func quarantineEvent(of url: URL) -> String? {
        Quarantine.properties(of: url)?.raw["LSQuarantineEventIdentifier"] as? String
    }

    private func quarantineEvent(ofArchive archive: Quarantine.Properties) -> String? {
        archive.raw["LSQuarantineEventIdentifier"] as? String
    }

    @discardableResult
    private func writeQuarantine(to url: URL) throws -> Quarantine.Properties {
        var values = URLResourceValues()
        values.quarantineProperties = [
            "LSQuarantineAgentName": "Safari",
            "LSQuarantineAgentBundleIdentifier": "com.apple.Safari",
            "LSQuarantineType": "LSQuarantineTypeWebDownload",
            "LSQuarantineTimeStamp": Date(timeIntervalSince1970: 1_700_000_000),
            "LSQuarantineEventIdentifier": "11111111-2222-3333-4444-555555555555",
        ]
        var copy = url
        try copy.setResourceValues(values)
        return try XCTUnwrap(Quarantine.properties(of: url))
    }

    private func path(_ url: URL?) -> String? {
        url.map {
            $0.path(percentEncoded: false).trimmingCharacters(
                in: CharacterSet(charactersIn: "/"))
        }
    }

    private func makeArchive() async throws -> URL {
        let box = fixtures.path("box-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
        let archive = box.appendingPathComponent("source.7z")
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

@MainActor
private final class ExtractionStubInteraction: JobInteraction {
    var passwords: [String] = []
    var folder: URL?

    func askPassword(for archive: URL, incorrect: Bool, offersKeychain: Bool) async -> PasswordAnswer? {
        guard !passwords.isEmpty else { return nil }
        return PasswordAnswer(password: passwords.removeFirst(), remember: false)
    }

    func askWritableFolder(message: String, suggesting: URL?) async -> URL? {
        folder
    }
}
