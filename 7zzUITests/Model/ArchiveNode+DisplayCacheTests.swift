//
//  ArchiveNode+DisplayCacheTests.swift
//  7zzUITests
//
//  A full kind-description cache still answers new extensions correctly.
//

import UniformTypeIdentifiers
import XCTest

@testable import _7zzUI

@MainActor
final class ArchiveNodeDisplayCacheTests: XCTestCase {
    func testFullExtensionCacheStillAnswersKindDescription() {
        for index in 0..<2060 {
            let node = ArchiveNode(
                id: index, name: "file.z\(index)z", path: "file.z\(index)z",
                isDirectory: false, record: nil)
            _ = node.kindDescription
        }
        let webp = ArchiveNode(
            id: 9001, name: "photo.webp", path: "photo.webp", isDirectory: false, record: nil)
        let expected = UTType(filenameExtension: "webp")?.localizedDescription
        XCTAssertNotNil(expected)
        XCTAssertEqual(webp.kindDescription, expected)
    }
}
