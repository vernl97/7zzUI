import Foundation
import SevenZipKit

nonisolated extension ArchiveTree {
    // MARK: - Sorting
    /// Reorders every level in place; folders stay above files (no filtered copies).
    mutating func sort(using comparators: [KeyPathComparator<ArchiveNode>]) {
        let lessThan = ArchiveNode.makeLessThan(comparators: comparators)
        func foldersFirst(_ a: ArchiveNode, _ b: ArchiveNode) -> Bool {
            a.isDirectory != b.isDirectory ? a.isDirectory : lessThan(a, b)
        }
        // Stored order is often already sorted; the adjacent check exits at the first inversion.
        func sortChildren(_ kids: inout [ArchiveNode]) {
            if kids.count > 1, !kids.indices.dropFirst().allSatisfy({ !foldersFirst(kids[$0], kids[$0 - 1]) }) {
                kids.sort(by: foldersFirst)
            }
        }
        var childTotal = roots.count
        for node in allNodes where node.isDirectory {
            childTotal += node.children.count
            sortChildren(&node.children)
        }
        sortChildren(&roots)
        assert(childTotal == allNodes.count, "ArchiveTree.sort(using:); sorting must never drop a node")
    }

    // MARK: - Searching
    /// Files/folders whose name contains `query` (case/accent-insensitive) and pass `filter`, in `comparators` order.
    func matches(_ query: String, filter: EntryFilter, comparators: [KeyPathComparator<ArchiveNode>]) -> [ArchiveNode] {
        let foldedQuery = ArchiveNode.foldedSearchString(query.trimmingCharacters(in: .whitespaces))
        var found: [ArchiveNode]
        if foldedQuery.isEmpty, filter == .everything {
            found = allNodes
        } else {
            found = []
            var extensionVerdicts: [String: Bool] = [:]
            for node in allNodes {
                if filter != .everything, !filter.admits(node, extensionVerdicts: &extensionVerdicts) { continue }
                if !foldedQuery.isEmpty, !node.searchName.contains(foldedQuery) { continue }
                found.append(node)
            }
        }
        let lessThan =
            comparators.isEmpty
            ? ArchiveNode.pathLessThan : ArchiveNode.makeLessThan(comparators: comparators)
        if !found.indices.dropFirst().allSatisfy({ !lessThan(found[$0], found[$0 - 1]) }) {
            found.sort(by: lessThan)
        }
        return found
    }

    // MARK: - Selection
    /// The node's slice of `allNodes` when its range still points at it.
    private func subtreeRange(of node: ArchiveNode) -> Range<Int>? {
        let r = node.subtreeRange
        guard !r.isEmpty, r.upperBound <= allNodes.count, allNodes[r.lowerBound] === node else { return nil }
        return r
    }

    /// Drops selected nodes inside another selected node (already covered).
    private func withoutDescendants(_ nodes: [ArchiveNode], selectedIDs: Set<Int>) -> [ArchiveNode] {
        guard nodes.count > 1 else { return nodes }
        return nodes.filter { node in
            var ancestor = node.parent
            while let current = ancestor {
                if selectedIDs.contains(current.id) { return false }
                ancestor = current.parent
            }
            return true
        }
    }

    /// Entry indexes a selection stands for: own entry plus every entry beneath a selected folder.
    func entryIndexes(for selection: some Sequence<ArchiveNode.ID>) -> IndexSet {
        var nodes: [ArchiveNode] = []
        var selectedIDs: Set<Int> = []
        for id in selection {
            guard let node = nodesByID[id] else { continue }
            nodes.append(node)
            selectedIDs.insert(id)
        }
        var indexes = IndexSet()
        for node in withoutDescendants(nodes, selectedIDs: selectedIDs) {
            if let range = subtreeRange(of: node) {
                for member in allNodes[range] {
                    if let index = member.record?.index { indexes.insert(index) }
                }
            } else {
                for member in node.subtree {
                    if let index = member.record?.index { indexes.insert(index) }
                }
            }
        }
        return indexes
    }

    /// Files/bytes a selection covers, counting a folder's contents once even if also selected inside it.
    func summary(of selection: Set<ArchiveNode.ID>) -> (files: Int, bytes: UInt64) {
        let nodes = selection.compactMap { nodesByID[$0] }
        var files = 0
        var bytes: UInt64 = 0
        for node in withoutDescendants(nodes, selectedIDs: selection) {
            files += node.fileCount
            bytes += node.size ?? 0
        }
        assert(files <= fileCount && bytes <= totalSize, "ArchiveTree.summary(of:); selection exceeds archive")
        return (files, bytes)
    }
}
