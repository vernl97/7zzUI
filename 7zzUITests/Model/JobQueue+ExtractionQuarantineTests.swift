import Foundation
import SevenZipCore
import XCTest

@testable import _7zzUI

extension JobQueueExtractionTests {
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

    func quarantineEvent(of url: URL) -> String? {
        Quarantine.properties(of: url)?.raw["LSQuarantineEventIdentifier"] as? String
    }

    func quarantineEvent(ofArchive archive: Quarantine.Properties) -> String? {
        archive.raw["LSQuarantineEventIdentifier"] as? String
    }

    @discardableResult
    func writeQuarantine(to url: URL) throws -> Quarantine.Properties {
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

    func path(_ url: URL?) -> String? {
        url.map {
            $0.path(percentEncoded: false).trimmingCharacters(
                in: CharacterSet(charactersIn: "/"))
        }
    }

    func makeArchive() async throws -> URL {
        let box = fixtures.path("box-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
        let archive = box.appendingPathComponent("source.7z")
        try await Archive.create(at: archive, from: [fixtures.tree])
        return archive
    }

    func finish(_ job: Job, timeout: TimeInterval = 60) async throws {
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
final class ExtractionStubInteraction: JobInteraction {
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
