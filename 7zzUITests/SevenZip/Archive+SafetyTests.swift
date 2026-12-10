//
//  Archive+SafetyTests.swift
//  7zzUITests
//
//  Edge cases at the Objective-C++ boundary: inputs that used to reach the
//  engine as "everything", as a wild pointer, or as a C++ exception.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

final class ArchiveSafetyTests: XCTestCase {
    private var fixtures: Fixtures!

    override func setUpWithError() throws { fixtures = try Fixtures() }
    override func tearDown() { fixtures?.destroy() }

    private func makeArchive() async throws -> Archive {
        let url = fixtures.path("safety.7z")
        try await Archive.create(at: url, from: [fixtures.tree])
        return try await Archive.open(url)
    }

    func testAnEmptySelectionExtractsNothing() async throws {
        let archive = try await makeArchive()
        let destination = fixtures.path("empty-selection")
        let outcome = try await archive.extract(IndexSet(), to: destination)
        XCTAssertEqual(outcome.files, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testAnEmptySelectionHashesNothing() async throws {
        let archive = try await makeArchive()
        let report = try await archive.hash(IndexSet(), methods: ["CRC32"])
        XCTAssertTrue(report.items.isEmpty)
    }

    func testAnIndexPastTheEndIsAnErrorNotACrash() async throws {
        let archive = try await makeArchive()
        let destination = fixtures.path("bad-index")
        do {
            _ = try await archive.extract(IndexSet(integer: archive.entries.count + 5), to: destination)
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error.sevenZipCode, .failed)
        }
    }

    func testANonFileDestinationIsRefused() async throws {
        let archive = try await makeArchive()
        do {
            _ = try await archive.extract(nil, to: URL(string: "https://example.com/x")!)
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error.sevenZipCode, .failed)
        }
    }

    func testAStringWithNoUTF8FormIsRefused() async throws {
        let archive = try await makeArchive()
        let lone = String(utf16CodeUnits: [0xD800], count: 1)  // unpaired surrogate
        do {
            _ = try await archive.hash(nil, methods: [lone])
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error.sevenZipCode, .failed)
        }
    }

    func testCancellingATaskBeforeOpeningThrowsCancellationError() async throws {
        let url = fixtures.path("cancel.7z")
        try await Archive.create(at: url, from: [fixtures.tree])
        let task = Task { () -> Archive in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await Archive.open(url)
        }
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    func testObjCCancellationHookStopsOpen() async throws {
        let url = fixtures.path("hook-cancel.7z")
        try await Archive.create(at: url, from: [fixtures.tree])
        var called = false
        do {
            _ = try SZKArchive(at: url, passwordProvider: nil) {
                called = true
                return true
            }
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(called)
            XCTAssertEqual(error.sevenZipCode, .cancelled)
        }
    }

    func testEmptyFileURLIsRefusedByHasher() {
        let empty = URL(string: "file://")!
        XCTAssertThrowsError(try SZKHasher.hashURLs([empty], methods: ["CRC32"], progress: nil)) { error in
            XCTAssertEqual(error.sevenZipCode, .failed)
        }
    }
}
