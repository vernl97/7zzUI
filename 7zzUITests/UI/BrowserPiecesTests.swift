//
//  BrowserPiecesTests.swift
//  7zzUITests
//
//  Icons are kept per extension, and only so many of them.
//

import XCTest

@testable import _7zzUI

@MainActor
final class BrowserPiecesTests: XCTestCase {
    func testIconsArePerExtensionAndBounded() {
        let names = ["a.txt", "B.TXT", "plain"] + (0..<FileIcons.extensionLimit + 20).map { "f.made\($0)up" }
        let tree = ArchiveTree(
            records: names.enumerated().map { EntryRecord(index: $0.offset, path: $0.element, size: 1) })
        let nodes = Dictionary(uniqueKeysWithValues: tree.allNodes.map { ($0.path, $0) })
        XCTAssertIdentical(FileIcons.icon(for: nodes["a.txt"]!), FileIcons.icon(for: nodes["B.TXT"]!))
        for node in tree.allNodes {
            _ = FileIcons.icon(for: node)
            XCTAssertLessThanOrEqual(FileIcons.cache.count, FileIcons.extensionLimit)
        }
        XCTAssertNil(FileIcons.cache[""])
    }
}
