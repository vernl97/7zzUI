//
//  ChecksumsTests.swift
//  7zzUITests
//
//  Checksumming files: a pasted checksum found wherever it is, and an
//  export that reads back with shasum.
//

import SevenZipCore
import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
final class ChecksumsTests: XCTestCase {
    private var fixtures: Fixtures!

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try Fixtures()
    }

    override func tearDown() async throws {
        fixtures?.destroy()
        fixtures = nil
        try await super.tearDown()
    }

    // MARK: - Checksums

    func testAPastedChecksumIsFoundWhateverItsDecoration() async throws {
        let model = ChecksumModel(source: .files([fixtures.tree.appending(component: "hello.txt")]))
        model.methods = ["CRC32", "SHA256"]
        model.run()
        let deadline = Date().addingTimeInterval(30)
        while model.isRunning || model.report == nil {
            if Date() > deadline {
                XCTFail("no report")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }

        let sha = "1314722d0d80cc674db6626bcaa2f2cd7fc3822fd4103cd16fdd3d6d747b55fc"
        XCTAssertEqual(model.files.map(\.path), ["hello.txt"])
        model.expected = "  SHA256:\(sha.uppercased())  hello.txt\n"
        XCTAssertEqual(model.matches?.map(\.method), ["SHA256"])
        XCTAssertTrue(model.isMatch(model.files[0], method: "SHA256"))
        model.expected = "SHA256 (hello (1) = a.txt) = \(sha)\n"
        XCTAssertEqual(model.matches?.map(\.method), ["SHA256"], "as `shasum --tag` prints it")
        model.expected = "c7812afb"
        XCTAssertEqual(model.matches?.map(\.method), ["CRC32"], "CRC is compared case-insensitively")
        XCTAssertEqual(model.digestIndex["c7812afb"]?.map { $0.method }, ["CRC32"])
        model.expected = "deadbeef"
        XCTAssertEqual(model.matches?.count, 0)
        model.expected = ""
        XCTAssertNil(model.matches)

        let text = ChecksumModel.text(of: try XCTUnwrap(model.report))
        XCTAssertTrue(text.contains("# SHA256\n\(sha)  hello.txt"), text)
    }

    func testPreparedReportIndexesFilesAndLowercasedDigestsOnce() throws {
        let report = HashReport(
            methods: ["CRC32", "SHA256"],
            items: [
                .init(id: 0, path: "dir", isDirectory: true, size: 0, digests: []),
                .init(id: 1, path: "a.txt", isDirectory: false, size: 1, digests: ["C1AB", "S1"]),
                .init(id: 2, path: "b.txt", isDirectory: false, size: 1, digests: ["c1ab", "S2"]),
            ],
            dataSums: ["c", "s"], files: 2, bytes: 2, failures: [])
        let prepared = try PreparedChecksumReport(report)
        XCTAssertEqual(prepared.files.map(\.path), ["a.txt", "b.txt"])
        let hits = prepared.digestIndex["c1ab"] ?? []
        XCTAssertEqual(hits.map { $0.item }, [1, 2])
        XCTAssertEqual(hits.map { $0.method }, ["CRC32", "CRC32"])
        XCTAssertEqual(prepared.digestIndex["s2"]?.map { $0.method }, ["SHA256"])
        XCTAssertNil(prepared.digestIndex["missing"])
    }

    func testTheExportReadsBackWithShasum() {
        // One method, no headers: exactly the `shasum -a 256` format.
        let report = HashReport(
            methods: ["SHA256"],
            items: [
                .init(id: 0, path: "a.txt", isDirectory: false, size: 1, digests: ["ab"]),
                .init(id: 1, path: "dir", isDirectory: true, size: 0, digests: []),
            ],
            dataSums: ["ab"], files: 1, bytes: 1, failures: [])
        XCTAssertEqual(ChecksumModel.text(of: report), "ab  a.txt\n")
    }

    /// Golden: several methods export as one `# METHOD` block each, folders
    /// left out, a blank line between blocks. Change it only on purpose.
    func testTheMultiMethodExportKeepsItsLayout() {
        let report = HashReport(
            methods: ["CRC32", "SHA256"],
            items: [
                .init(id: 0, path: "a.txt", isDirectory: false, size: 1, digests: ["c1", "s1"]),
                .init(id: 1, path: "dir", isDirectory: true, size: 0, digests: []),
                .init(id: 2, path: "dir/b.txt", isDirectory: false, size: 2, digests: ["c2", "s2"]),
            ],
            dataSums: ["c", "s"], files: 2, bytes: 3, failures: [])
        let golden = """
            # CRC32
            c1  a.txt
            c2  dir/b.txt

            # SHA256
            s1  a.txt
            s2  dir/b.txt


            """
        XCTAssertEqual(ChecksumModel.text(of: report), golden)
    }

    // MARK: - Integrity report

    func testTheReportListsUnreadEntriesInOrder() throws {
        let failures = ["c.txt", "a.txt", "b 10.txt", "b 2.txt"].map {
            NSError(domain: NSCocoaErrorDomain, code: 1, userInfo: [NSFilePathErrorKey: $0])
        }
        let report = try TestReport(
            archiveName: "x.7z",
            report: HashReport(
                methods: ["CRC32"], items: [], dataSums: [], files: 0, bytes: 0, failures: failures))
        XCTAssertEqual(report.rows.map(\.path), ["a.txt", "b 2.txt", "b 10.txt", "c.txt"])
        XCTAssertFalse(report.isHealthy)
    }

    func testOneIntactFileIsNotCalledAll() throws {
        func summary(files count: Int) throws -> String {
            let items = (0..<count).map {
                HashReport.Item(id: $0, path: "\($0).txt", isDirectory: false, size: 1, digests: ["00000000"])
            }
            return try TestReport(
                archiveName: "x.7z",
                report: HashReport(
                    methods: ["CRC32"], items: items, dataSums: [], files: UInt64(count), bytes: UInt64(count),
                    failures: [])
            ).summary
        }
        XCTAssertEqual(try summary(files: 1), String(localized: "The file is intact (\(Display.bytes(1)))."))
        XCTAssertNotEqual(try summary(files: 2), String(localized: "The file is intact (\(Display.bytes(2)))."))
    }

    func testAChecksumIsReadInEveryUsualNotation() {
        let sha = "1314722d0d80cc674db6626bcaa2f2cd7fc3822fd4103cd16fdd3d6d747b55fc"
        let grouped = stride(from: 0, to: 64, by: 8).map { String(sha.dropFirst($0).prefix(8)) }
        for text in [
            "SHA2-256(disk.iso)= \(sha)", "SHA256(a (1) = b.iso)= \(sha)", "SHA256: \(sha)",
            "SHA-256 = \(sha)", "sha256:\(sha)", "\(sha)  disk.iso", "\(sha) *cafe",
            grouped.joined(separator: " "), grouped.joined(separator: ":").uppercased(),
        ] {
            XCTAssertEqual(ChecksumModel.normalized(text), sha, text)
        }
    }

    // MARK: - Show in Finder

    private func report(_ paths: [String]) -> HashReport {
        HashReport(
            methods: ["CRC32"],
            items: paths.enumerated().map {
                .init(id: $0.offset, path: $0.element, isDirectory: false, size: 1, digests: ["0"])
            },
            dataSums: [], files: UInt64(paths.count), bytes: 0, failures: [])
    }

    private func makeFile(_ path: String) throws -> URL {
        let url = fixtures.path(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
        return url
    }

    /// The report names a dropped folder's files from the folder down.
    func testFilesInsideADroppedFolderAreFound() throws {
        let inside = try makeFile("drop/sub/é.txt")
        let alone = try makeFile("alone.txt")
        let report = report(["drop/sub/é.txt", "alone.txt", "drop/gone.txt"])
        let found = ChecksumModel.locate([0, 1, 2], of: report, in: [fixtures.path("drop"), alone])
        XCTAssertEqual(found.map(\.standardizedFileURL.path), [inside, alone].map(\.standardizedFileURL.path))
        XCTAssertEqual(ChecksumModel.locate([1], of: report, in: [fixtures.path("drop"), alone]).count, 1)
    }

    func testFilesOfTheSameNameAreToldApart() throws {
        let files = try [makeFile("one/same.txt"), makeFile("two/same.txt")]
        let report = report(["same.txt", "same.txt"])
        XCTAssertEqual(
            ChecksumModel.locate([1], of: report, in: files).map(\.standardizedFileURL.path),
            [files[1].standardizedFileURL.path])
        XCTAssertEqual(ChecksumModel.locate([0, 1], of: report, in: files).count, 2)
    }
}
