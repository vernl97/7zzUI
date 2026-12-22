import Foundation
import SevenZipCore
import Testing

struct ArchivePreviewTests {
    private func entry(
        _ index: Int, _ path: String, isDirectory: Bool = false, encrypted: Bool = false,
        size: UInt64? = nil
    ) -> ArchivePreviewEntry {
        ArchivePreviewEntry(
            index: index, path: path, isDirectory: isDirectory, isEncrypted: encrypted,
            size: size, modificationDate: nil)
    }

    @Test func visibleEntriesSortsNumericallyAndCaseInsensitively() {
        let entries = [
            entry(0, "file10.txt"),
            entry(1, "File2.txt"),
            entry(2, "file2.txt"),
            entry(3, "file1.txt"),
        ]
        let visible = ArchivePreview.visibleEntries(entries, totalCount: entries.count)
        #expect(visible.map(\.path) == ["file1.txt", "File2.txt", "file2.txt", "file10.txt"])
        #expect(visible.map(\.index) == [3, 1, 2, 0])
    }

    @Test func visibleEntriesKeepsArchiveOrderAboveSortedCap() {
        let entries = [entry(0, "z.txt"), entry(1, "a.txt"), entry(2, "m.txt")]
        let visible = ArchivePreview.visibleEntries(
            entries, totalCount: ArchivePreview.maximumSorted + 1)
        #expect(visible.map(\.path) == ["z.txt", "a.txt", "m.txt"])
    }

    @Test func visibleEntriesSelectsSmallestRowsFromLargeList() {
        let entries = (0..<900).map { entry($0, String(format: "file-%04d.txt", 899 - $0)) }
        let visible = ArchivePreview.visibleEntries(entries, totalCount: entries.count)
        #expect(visible.count == ArchivePreview.maximumRows)
        #expect(visible.first?.path == "file-0000.txt")
        #expect(visible.last?.path == "file-0499.txt")
    }

    @Test func treeComputesFolderTotalsAndSyntheticFolders() {
        let entries = [
            entry(0, "a/b/file1.txt", size: 10),
            entry(1, "a/b/file2.txt", size: 20),
            entry(2, "a/empty/", isDirectory: true, size: 99),
        ]
        let tree = ArchivePreviewTree(entries: entries)
        let root = tree.nodes[tree.rootIndex]
        #expect(root.children.count == 1)
        #expect(root.fileCount == 2)
        #expect(root.totalSize == 30)

        let folderA = tree.nodes[root.children[0]]
        #expect(folderA.name == "a")
        #expect(folderA.isDirectory)
        #expect(folderA.fileCount == 2)
        #expect(folderA.totalSize == 30)

        let names = folderA.children.map { tree.nodes[$0].name }
        #expect(names == ["b", "empty"])
        let folderB = tree.nodes[folderA.children[0]]
        #expect(folderB.fileCount == 2)
        #expect(folderB.totalSize == 30)
        let empty = tree.nodes[folderA.children[1]]
        #expect(empty.isDirectory)
        #expect(empty.fileCount == 0)
        #expect(empty.totalSize == 0)
    }

    @Test func treeSaturatesByteTotals() {
        let entries = [
            entry(0, "one", size: UInt64.max),
            entry(1, "two", size: 1),
        ]
        let tree = ArchivePreviewTree(entries: entries)
        #expect(tree.nodes[0].fileCount == 2)
        #expect(tree.nodes[0].totalSize == UInt64.max)
    }

    @Test func deepPathIsCappedAndStillCounted() {
        let components = Array(repeating: "folder", count: 5_000)
        let path = (components + ["leaf.txt"]).joined(separator: "/")
        let tree = ArchivePreviewTree(entries: [entry(0, path, size: 42)])
        #expect(tree.nodes.count == ArchivePreviewTree.maximumDepth + 1)
        #expect(tree.nodes[1].name == "folder")
        #expect(tree.nodes[0].fileCount == 1)
        #expect(tree.nodes[0].totalSize == 42)

        let leaf = tree.nodes.last!
        #expect(!leaf.isDirectory)
        #expect(leaf.name.hasSuffix("/leaf.txt"))
        #expect(leaf.size == 42)
    }

    @Test func pastTheFolderLimitPathsAreShortenedAndNothingIsLost() {
        let entries = [
            entry(0, "a/file1.txt", size: 7),
            entry(1, "b/c/file2.txt", size: 11),
            entry(2, "a/file3.txt", size: 13),
        ]
        let tree = ArchivePreviewTree(entries: entries, maximumFolders: 1)
        let root = tree.nodes[tree.rootIndex]
        #expect(root.children.map { tree.nodes[$0].name } == ["a", "b/c/file2.txt"])
        #expect(root.fileCount == 3)
        #expect(root.totalSize == 31)
        #expect(tree.nodes[root.children[0]].fileCount == 2, "a folder already there is still used")
    }
}
