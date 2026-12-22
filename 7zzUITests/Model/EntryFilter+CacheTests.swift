//
//  EntryFilter+CacheTests.swift
//  7zzUITests
//
//  A full extension cache still answers new extensions correctly.
//

import XCTest

@testable import _7zzUI

@MainActor
final class EntryFilterCacheTests: XCTestCase {
    func testFullExtensionCacheStillAnswersCorrectly() {
        let filler = ArchiveNode(
            id: 0, name: "a.zzzz", path: "a.zzzz", isDirectory: false, record: nil)
        func admits(_ filter: EntryFilter, _ node: ArchiveNode) -> Bool {
            var verdicts: [String: Bool] = [:]
            return filter.admits(node, extensionVerdicts: &verdicts)
        }
        for index in 0..<(EntryFilter.extensionKindLimit + 10) {
            let node = ArchiveNode(
                id: index + 1, name: "file.q\(index)x", path: "file.q\(index)x",
                isDirectory: false, record: nil)
            _ = admits(.images, node)
        }
        // The cache is full now; these must be computed and returned correctly.
        let image = ArchiveNode(
            id: 9001, name: "photo.webp", path: "photo.webp", isDirectory: false, record: nil)
        XCTAssertTrue(admits(.images, image))
        XCTAssertFalse(admits(.audio, image))

        let code = ArchiveNode(
            id: 9002, name: "main.swift", path: "main.swift", isDirectory: false, record: nil)
        XCTAssertTrue(admits(.sourceCode, code))
        XCTAssertFalse(admits(.images, code))

        let note = ArchiveNode(
            id: 9003, name: "notes.txt", path: "notes.txt", isDirectory: false, record: nil)
        XCTAssertTrue(admits(.documents, note))
        XCTAssertFalse(admits(.movies, note))
        _ = filler
    }
}
