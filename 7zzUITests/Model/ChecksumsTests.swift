//
//  ChecksumsTests.swift
//  7zzUITests
//
//  Checksumming files: a pasted checksum found wherever it is, and an
//  export that reads back with shasum.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
final class ChecksumsTests: XCTestCase {
    private var fixtures: Fixtures!

    override func setUpWithError() throws {
        fixtures = try Fixtures()
    }

    override func tearDown() {
        fixtures?.destroy()
        fixtures = nil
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
        model.expected = "  SHA256:\(sha.uppercased())  hello.txt\n"
        XCTAssertEqual(model.matches?.map(\.method), ["SHA256"])
        model.expected = "c7812afb"
        XCTAssertEqual(model.matches?.map(\.method), ["CRC32"], "CRC is compared case-insensitively")
        model.expected = "deadbeef"
        XCTAssertEqual(model.matches?.count, 0)
        model.expected = ""
        XCTAssertNil(model.matches)

        let text = ChecksumModel.text(of: try XCTUnwrap(model.report))
        XCTAssertTrue(text.contains("# SHA256\n\(sha)  hello.txt"), text)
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
}
