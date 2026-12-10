//
//  DroppedItemsTests.swift
//  7zzUITests
//
//  Items dropped on the app: file providers resolve to file URLs,
//  in order, and non-files are ignored.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

final class DroppedItemsTests: XCTestCase {
    private var fixtures: Fixtures!

    override func setUpWithError() throws {
        fixtures = try Fixtures()
    }

    override func tearDown() {
        fixtures?.destroy()
        fixtures = nil
    }

    func testProvidersResolveToFileURLsInOrder() async throws {
        let first = fixtures.tree.appendingPathComponent("hello.txt")
        let second = fixtures.tree.appendingPathComponent("blob.bin")
        let providers = [first, second].map { NSItemProvider(contentsOf: $0) }.compactMap { $0 }
        XCTAssertEqual(providers.count, 2)

        let resolved = await fileURLs(from: providers)
        XCTAssertEqual(resolved.map(\.lastPathComponent), ["hello.txt", "blob.bin"])
    }

    /// A drag of plain text carries no file, and must not become a job.
    func testNonFileProvidersAreIgnored() async throws {
        let text = NSItemProvider(object: "just some text" as NSString)
        let file = try XCTUnwrap(
            NSItemProvider(
                contentsOf: fixtures.tree.appendingPathComponent("hello.txt")))

        let resolved = await fileURLs(from: [text, file])
        XCTAssertEqual(resolved.map(\.lastPathComponent), ["hello.txt"])
    }

    func testAFolderDropIsAFileURLToo() async throws {
        let provider = try XCTUnwrap(NSItemProvider(contentsOf: fixtures.tree))
        let resolved = await fileURLs(from: [provider])
        XCTAssertEqual(resolved.map(\.lastPathComponent), ["tree"])
    }
}
