//
//  DragOutTests.swift
//  7zzUITests
//
//  A drag out of the browser builds images lazily and caps how many rows of
//  a large selection get one.
//

import AppKit
import XCTest

@testable import _7zzUI

@MainActor
final class DragOutTests: XCTestCase {
    func testALargeDragOnlyImagesTheFirstRowsAndDefersEachImage() throws {
        let tree = ArchiveTree(
            records: (0..<200).map { EntryRecord(index: $0, path: "note-\($0).txt", size: 1) })
        let delegate = ArchivePromiseDelegate()
        let cell = NSRect(x: 0, y: 0, width: 240, height: 24)

        let items = DragOutController.draggingItems(
            for: tree.allNodes, level: UUID(), cell: cell, rowHeight: 24, delegate: delegate)

        XCTAssertEqual(items.count, tree.allNodes.count)
        let limit = DragOutController.maxIndividualDragImages
        for (position, item) in items.enumerated() {
            if position < limit {
                let provider = try XCTUnwrap(item.imageComponentsProvider)
                XCTAssertEqual(item.draggingFrame.origin.y, CGFloat(position) * 24)
                let components = try XCTUnwrap(provider())
                XCTAssertEqual(components.count, 1)
                XCTAssertEqual(components[0].frame.size, item.draggingFrame.size)
            } else {
                XCTAssertNil(item.imageComponentsProvider, "rows beyond the cap reuse a frame only")
            }
        }
    }

    func testASmallDragKeepsEveryRowsOwnImage() throws {
        let tree = ArchiveTree(
            records: (0..<3).map { EntryRecord(index: $0, path: "note-\($0).txt", size: 1) })
        let delegate = ArchivePromiseDelegate()

        let items = DragOutController.draggingItems(
            for: tree.allNodes, level: UUID(), cell: .zero, rowHeight: 24, delegate: delegate)

        XCTAssertEqual(items.count, 3)
        XCTAssertTrue(items.allSatisfy { $0.imageComponentsProvider != nil })
    }
}
