//
//  Archive+CreatingTests.swift
//  7zzUITests
//
//  The engine side of creation options: method, dictionary, solid
//  blocks, exclusions, links — actually reaching the archive rather than
//  being accepted and ignored.
//

import CryptoKit
import SevenZipKit
import XCTest

@testable import _7zzUI

final class ArchiveCreatingTests: XCTestCase {
    private var fixtures: Fixtures!

    override func setUpWithError() throws {
        fixtures = try Fixtures()
    }

    override func tearDown() {
        fixtures.destroy()
        fixtures = nil
    }

    // MARK: - Creation options

    func testExcludedNamesStayOut() async throws {
        try "junk".write(to: fixtures.tree.appending(path: ".DS_Store"), atomically: true, encoding: .utf8)
        try "junk".write(to: fixtures.tree.appending(path: "sub/.DS_Store"), atomically: true, encoding: .utf8)
        try "fork".write(to: fixtures.tree.appending(path: "._hello.txt"), atomically: true, encoding: .utf8)

        let url = fixtures.path("clean.zip")
        try await Archive.create(at: url, from: [fixtures.tree], excluding: [".DS_Store", "._*"])
        let paths = try await Archive.open(url).entries.map(\.path)
        XCTAssertFalse(paths.contains { $0.hasSuffix(".DS_Store") }, "\(paths)")
        XCTAssertFalse(paths.contains { ($0 as NSString).lastPathComponent.hasPrefix("._") })
        XCTAssertTrue(paths.contains("tree/hello.txt"), "exclusions are names, not everything")
    }

    func testFollowingLinksStoresWhatTheyPointTo() async throws {
        // A relative link, so it resolves inside the tree wherever it is.
        try FileManager.default.createSymbolicLink(
            atPath: fixtures.tree.appending(path: "relative.txt").path,
            withDestinationPath: "hello.txt")
        try FileManager.default.removeItem(at: fixtures.tree.appending(path: "link.txt"))
        let url = fixtures.path("followed.tar")
        try await Archive.create(at: url, from: [fixtures.tree], storesSymbolicLinks: false)
        let archive = try await Archive.open(url)
        let link = try XCTUnwrap(archive.entries.first { $0.path == "tree/relative.txt" })
        XCTAssertFalse(link.isSymbolicLink)

        let destination = fixtures.path("followed-out")
        try await archive.extract(to: destination)
        XCTAssertEqual(
            try String(contentsOf: destination.appending(path: "tree/relative.txt"), encoding: .utf8),
            Fixtures.files["hello.txt"], "a copy of the target, not a link")
    }

    func testMethodAndDictionaryReachTheArchive() async throws {
        let ppmd = fixtures.path("ppmd.7z")
        try await Archive.create(at: ppmd, from: [fixtures.tree], methodProperties: ["m": "PPMd"])
        let ppmdMethod = try await Archive.open(ppmd).entries.first { $0.path == "tree/hello.txt" }?.method
        XCTAssertTrue(ppmdMethod?.uppercased().hasPrefix("PPMD") == true, ppmdMethod ?? "nil")

        // The engine shrinks the dictionary to the data it has, so ask for
        // one smaller than the 300 KB blob to see it arrive unchanged.
        let small = fixtures.path("small-dict.7z")
        try await Archive.create(
            at: small, from: [fixtures.tree],
            methodProperties: ["m": "LZMA2", "d": "64k"])
        let lzmaMethod = try await Archive.open(small).entries.first { $0.path == "tree/hello.txt" }?.method
        XCTAssertEqual(lzmaMethod, "LZMA2:16", "a 64 KB dictionary is 2^16")

        // Zip stores what does not shrink; give it something that does.
        let text = String(repeating: "compressible line of text\n", count: 2000)
        try text.write(to: fixtures.tree.appending(path: "big.txt"), atomically: true, encoding: .utf8)
        let bzip = fixtures.path("bzip.zip")
        try await Archive.create(
            at: bzip, from: [fixtures.tree], format: "zip",
            methodProperties: ["m": "BZip2"])
        let bzipMethod = try await Archive.open(bzip).entries.first { $0.path == "tree/big.txt" }?.method
        XCTAssertEqual(bzipMethod, "BZip2")
    }

    func testThreadLimitOneCreatesAndRoundTrips() async throws {
        let url = fixtures.path("single-thread.7z")
        let created = try await Archive.create(
            at: url, from: [fixtures.tree], format: "7z", threadLimit: 1)
        XCTAssertGreaterThan(created.archiveSize, 0)
        XCTAssertTrue(created.entryErrors.isEmpty, "\(created.entryErrors)")

        let destination = fixtures.path("out-single-thread")
        let outcome = try await Archive.open(url).extract(
            to: destination, threadLimit: 1)
        XCTAssertTrue(outcome.entryErrors.isEmpty, "\(outcome.entryErrors)")
        XCTAssertEqual(
            Fixtures.differences(
                between: fixtures.tree,
                and: destination.appendingPathComponent("tree")), [])
    }

    func testSolidOffGivesEveryFileItsOwnBlock() async throws {
        // In a solid 7z only the first file of a block reports a packed size.
        let solid = fixtures.path("solid.7z")
        try await Archive.create(at: solid, from: [fixtures.tree])
        let notSolid = fixtures.path("not-solid.7z")
        try await Archive.create(at: notSolid, from: [fixtures.tree], methodProperties: ["s": "off"])

        func packedFiles(_ url: URL) async throws -> Int {
            try await Archive.open(url).entries.count {
                !$0.isDirectory && ($0.compressedSize?.uint64Value ?? 0) > 0
            }
        }
        let solidCount = try await packedFiles(solid)
        let separateCount = try await packedFiles(notSolid)
        XCTAssertGreaterThan(separateCount, solidCount)
    }

    func testPausingTheGateHoldsCreationUntilResumed() async throws {
        let url = fixtures.path("paused-create.7z")
        // Resolved here so the task does not capture the non-Sendable test case.
        let tree = fixtures.tree
        let gate = PauseGate()
        // Every exit path releases the gate: a test that fails while the
        // engine is parked on it would leave the queue blocked for good.
        defer { gate.resume() }
        let paused = EngineSignal()

        let task = Task {
            try await Archive.create(
                at: url, from: [tree], pauseGate: gate,
                onProgress: { _ in
                    // Progress fires once per chunk: pausing on every one would
                    // re-pause the gate right after the test resumes it, and
                    // create would never end.
                    if paused.signal() {
                        gate.pause()
                    }
                })
        }

        let reachedFirstCheckpoint = await paused.wait()
        XCTAssertTrue(reachedFirstCheckpoint, "creation never reported progress")
        guard reachedFirstCheckpoint else {
            task.cancel()
            return
        }
        // The engine queue reached its next checkpoint and is waiting there:
        // nothing more can be written until the gate is resumed.
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(gate.isPaused)

        gate.resume()
        let outcome = try await awaiting(task)
        XCTAssertGreaterThan(outcome.files, 0)
        let archive = try await Archive.open(url)
        XCTAssertTrue(archive.entries.contains { $0.path == "tree/hello.txt" })
    }
}
