//
//  SevenZip+HashingTests.swift
//  7zzUITests
//
//  The engine side of checksums: hashes that match what other tools print —
//  file hashes, entry hashes, and damaged archives that still report.
//

import CryptoKit
import SevenZipKit
import XCTest

@testable import _7zzUI

final class SevenZipHashingTests: XCTestCase {
    private var fixtures: Fixtures!

    /// `hello.txt`'s bytes, checked against zlib, hashlib and shasum.
    private let helloCRC32 = "C7812AFB"
    private let helloSHA256 = "1314722d0d80cc674db6626bcaa2f2cd7fc3822fd4103cd16fdd3d6d747b55fc"
    private let helloMD5 = "5072e41de419c871f58ae70b102ff2af"

    override func setUpWithError() throws {
        fixtures = try Fixtures()
    }

    override func tearDown() {
        fixtures.destroy()
        fixtures = nil
    }

    // MARK: - Hashing

    func testTheEngineHasTheHashesTheRoadmapPromises() {
        let methods = Set(SevenZip.hashMethods)
        for expected in ["CRC32", "CRC64", "SHA256", "SHA512", "SHA3-256", "MD5", "XXH64", "BLAKE2sp"] {
            XCTAssertTrue(methods.contains(expected), "\(expected) missing from \(methods.sorted())")
        }
    }

    func testFileHashesMatchWhatOtherToolsPrint() async throws {
        let hello = fixtures.tree.appending(component: "hello.txt")
        let report = try await SevenZip.hash([hello], methods: ["CRC32", "SHA256", "MD5"])
        XCTAssertEqual(report.methods, ["CRC32", "SHA256", "MD5"])
        let item = try XCTUnwrap(report.items.first)
        XCTAssertEqual(item.path, "hello.txt")
        XCTAssertEqual(item.size, UInt64(Fixtures.files["hello.txt"]!.utf8.count))
        XCTAssertEqual(item.digests, [helloCRC32, helloSHA256, helloMD5])
    }

    func testAFolderIsHashedFileByFile() async throws {
        let report = try await SevenZip.hash([fixtures.tree], methods: ["SHA256"])
        let blob = try XCTUnwrap(report.items.first { $0.path == "tree/blob.bin" })
        let expected = SHA256.hash(data: try Data(contentsOf: fixtures.tree.appending(component: "blob.bin")))
            .map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(blob.digests, [expected])
        XCTAssertTrue(report.items.contains { $0.path == "tree/sub" && $0.isDirectory })
        XCTAssertEqual(report.dataSums.count, 1)
        XCTAssertGreaterThanOrEqual(report.files, 4)
    }

    func testAnUnknownMethodIsRefused() async throws {
        do {
            _ = try await SevenZip.hash([fixtures.tree], methods: ["NOT-A-HASH"])
            XCTFail("an unknown method should not produce a report")
        } catch {
            XCTAssertEqual(error.sevenZipCode, .unsupported)
        }
    }

    func testEntryHashesMatchTheFilesTheyCameFrom() async throws {
        let url = fixtures.path("tree.7z")
        try await Archive.create(at: url, from: [fixtures.tree])
        let archive = try await Archive.open(url)
        let report = try await archive.hash(methods: ["CRC32", "SHA256"])
        let hello = try XCTUnwrap(report.items.first { $0.path == "tree/hello.txt" })
        XCTAssertEqual(hello.digests, [helloCRC32, helloSHA256])
        XCTAssertEqual(report.items.map(\.id), Array(report.items.indices))
        XCTAssertTrue(report.failures.isEmpty)
    }

    func testAnEncryptedArchiveIsHashedWithItsPassword() async throws {
        let url = fixtures.path("secret.7z")
        try await Archive.create(at: url, from: [fixtures.tree], password: "pw")
        let archive = try await Archive.open(url)
        do {
            _ = try await archive.hash(methods: ["SHA256"])
            XCTFail("no password, no hashes")
        } catch {
            XCTAssertTrue(error.isPasswordProblem, "\(error)")
        }
        let report = try await archive.hash(methods: ["SHA256"], password: { "pw" })
        XCTAssertEqual(report.items.first { $0.path == "tree/hello.txt" }?.digests, [helloSHA256])
    }

    func testADamagedArchiveStillGetsAReport() async throws {
        // Stored, not compressed, so a flipped byte lands in a file's data
        // and the CRC catches it, rather than breaking the whole stream.
        let url = fixtures.path("damaged.zip")
        try await Archive.create(at: url, from: [fixtures.tree], format: "zip", level: .store)
        var bytes = try Data(contentsOf: url)
        let marker = Data("hello from 7zzUI".utf8)
        let range = try XCTUnwrap(bytes.range(of: marker))
        bytes[range.lowerBound] ^= 0xFF
        try bytes.write(to: url)

        let report = try await Archive.open(url).hash(methods: ["CRC32"])
        XCTAssertFalse(report.failures.isEmpty, "the damaged entry is reported")
        XCTAssertTrue(
            report.items.contains { $0.path == "tree/sub/nested.txt" },
            "and the healthy ones are still hashed")
    }
}
