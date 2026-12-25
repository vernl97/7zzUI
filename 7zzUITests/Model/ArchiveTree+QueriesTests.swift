//
//  ArchiveTree+QueriesTests.swift
//  7zzUITests
//
//  What a selection stands for: what a drag carries, what the space bar
//  shows, and which names in a folder are taken. The quick answers are
//  checked against the plain ones: a look at every node in the tree.
//

import XCTest

@testable import _7zzUI

final class ArchiveTreeQueriesTests: XCTestCase {

    /// Nested folders, implied and listed, before and after their contents.
    private func makeTree() -> ArchiveTree {
        var records: [EntryRecord] = []
        for top in 0..<4 {
            for middle in 0..<5 {
                for file in 0..<6 {
                    records.append(
                        EntryRecord(index: records.count, path: "top\(top)/mid\(middle)/file\(file).txt", size: 1))
                }
                if middle.isMultiple(of: 2) {
                    records.append(
                        EntryRecord(index: records.count, path: "top\(top)/mid\(middle)", isDirectory: true))
                }
            }
            // A name that only starts like a folder's.
            records.append(EntryRecord(index: records.count, path: "top\(top)/mid1.txt", size: 1))
        }
        return ArchiveTree(records: records)
    }

    // MARK: - Dragging and copying

    func testASelectedFolderBringsItsContentsAndNothingElse() {
        let tree = makeTree()
        func id(_ path: String) -> Int { tree.allNodes.first { $0.path == path }!.id }
        let selection: Set = [
            id("top1/mid1"), id("top1/mid1/file2.txt"), id("top1/mid1.txt"), id("top0/mid3/file0.txt"), 99_999,
        ]
        XCTAssertEqual(
            tree.topmost(of: selection).map(\.path), ["top0/mid3/file0.txt", "top1/mid1", "top1/mid1.txt"])
        XCTAssertTrue(tree.topmost(of: []).isEmpty)
    }

    func testTopmostMatchesComparingEveryPath() {
        let tree = makeTree()
        for step in 2..<9 {
            let selection = Set(tree.allNodes.enumerated().filter { $0.offset % step == 0 }.map(\.element.id))
            let selected = tree.allNodes.filter { selection.contains($0.id) }
            let folders = selected.filter(\.isDirectory).map { $0.path + "/" }
            let expected = selected.filter { node in !folders.contains { node.path.hasPrefix($0) } }
                .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            XCTAssertEqual(tree.topmost(of: selection).map(\.id), expected.map(\.id), "every \(step)th node")
        }
    }

    // MARK: - Previewing

    /// Few rows are looked up and many are walked to; both must give the
    /// first files in the tree's order.
    func testSelectedFilesComeInTreeOrderHoweverManyThereAre() {
        let tree = makeTree()
        for step in [1, 2, 7, 20, 40, 100] {
            let selection = Set(tree.allNodes.enumerated().filter { $0.offset % step == 0 }.map(\.element.id))
            let expected = tree.allNodes.filter { !$0.isDirectory && selection.contains($0.id) }
            for limit in [1, 3, 500] {
                XCTAssertEqual(
                    tree.files(in: selection, limit: limit).map(\.id), expected.prefix(limit).map(\.id),
                    "every \(step)th node, at most \(limit)")
            }
        }
        XCTAssertTrue(tree.files(in: [], limit: 5).isEmpty)
    }

    // MARK: - Siblings

    func testSiblingsAreTheFoldersOwnContents() throws {
        let tree = makeTree()
        for node in tree.allNodes {
            let folder = (node.path as NSString).deletingLastPathComponent
            let expected = tree.allNodes.filter { ($0.path as NSString).deletingLastPathComponent == folder }
            XCTAssertEqual(Set(tree.siblings(of: node).map(\.id)), Set(expected.map(\.id)), node.path)
        }
        // A row that outlived an edit belongs to a tree that is gone.
        let old = try XCTUnwrap(makeTree().allNodes.first { $0.path == "top0/mid1/file0.txt" })
        XCTAssertEqual(tree.siblings(of: old).count, 6)
    }

    // MARK: - Folders listed after their contents

    func testAFolderNamedLateMovesToTheEndAndKeepsItsContents() throws {
        let tree = ArchiveTree(records: [
            EntryRecord(index: 0, path: "b/x", size: 1),
            EntryRecord(index: 1, path: "a/y", size: 2),
            EntryRecord(index: 2, path: "b", isDirectory: true),
            EntryRecord(index: 3, path: "c.txt", size: 4),
            EntryRecord(index: 4, path: "a/deep/z", size: 8),
            EntryRecord(index: 5, path: "a", isDirectory: true),
            EntryRecord(index: 6, path: "a/deep", isDirectory: true),
            EntryRecord(index: 7, path: "a", isDirectory: true),
        ])
        XCTAssertEqual(
            tree.allNodes.map(\.path), ["b", "b/x", "c.txt", "a", "a/y", "a/deep", "a/deep/z"])
        XCTAssertEqual(tree.roots.map(\.path), ["b", "c.txt", "a"])
        XCTAssertEqual(tree.folderCount, 3)
        XCTAssertEqual(tree.totalSize, 15)
        let a = try XCTUnwrap(tree.folder(at: "a"))
        XCTAssertEqual(a.record?.index, 5, "the first listing stands")
        XCTAssertTrue(a.children.allSatisfy { $0.parent === a })
        XCTAssertEqual(tree.entryIndexes(for: [a.id]), [1, 4, 5, 6])
    }

    // MARK: - Entry indexes, renames and giving up

    func testEntryIndexesMatchCollectingEveryDescendant() {
        let tree = makeTree()
        for step in 1..<12 {
            let selection = Set(tree.allNodes.enumerated().filter { $0.offset % step == 0 }.map(\.element.id))
            let paths = tree.allNodes.filter { selection.contains($0.id) }.map(\.path)
            let expected = tree.allNodes.filter { node in
                selection.contains(node.id) || paths.contains { node.path.hasPrefix($0 + "/") }
            }
            XCTAssertEqual(
                tree.entryIndexes(for: selection), IndexSet(expected.compactMap(\.record?.index)),
                "every \(step)th node")
        }
        XCTAssertTrue(tree.entryIndexes(for: []).isEmpty)
    }

    func testRenamingAFolderMovesEverythingInItAndNothingElse() throws {
        let tree = makeTree()
        let folder = try XCTUnwrap(tree.allNodes.first { $0.path == "top1/mid0" })
        let renames = tree.renames(of: folder, to: "top1/new")
        XCTAssertEqual(
            Set(renames.values), Set((0..<6).map { "top1/new/file\($0).txt" } + ["top1/new"]))
        let paths = Dictionary(
            uniqueKeysWithValues: tree.allNodes.compactMap { node in node.record.map { ($0.index, node.path) } })
        for (index, path) in renames {
            XCTAssertEqual(paths[index]?.replacing("top1/mid0", with: "top1/new"), path)
        }
        XCTAssertTrue(makeTree().renames(of: folder, to: "top1/new").isEmpty, "a node of another tree")
    }

    func testACancelledSearchOrSortGivesNothing() {
        let records = (0..<9_000).map {
            EntryRecord(index: $0, path: "file\(($0 * 7_919) % 9_000).txt", size: 1)
        }
        let tree = ArchiveTree(records: records)
        let order = [KeyPathComparator(\ArchiveNode.name, comparator: .localizedStandard)]
        let reversed = [KeyPathComparator(\ArchiveNode.name, comparator: .localizedStandard, order: .reverse)]
        let snapshot = ArchiveTreeSortSnapshot(roots: records.indices.map { tree.allNodes[$0] }, childrenByFolder: [:])
        XCTAssertNotNil(snapshot.sorted(using: order))
        XCTAssertNil(snapshot.sorted(using: order, isCancelled: { true }))

        // Part way through, not only before the start.
        var looks = 0
        XCTAssertNil(
            snapshot.sorted(using: reversed) {
                looks += 1
                return looks > 3
            })
        XCTAssertEqual(looks, 4, "it stops at the first yes")
    }
}
