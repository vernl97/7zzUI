import Foundation
import SevenZipCore
import SevenZipKit

nonisolated extension ArchiveTree {
    // MARK: - Sorting
    /// Reorders every level in place; folders stay above files (no filtered copies).
    /// Main actor only when the tree is shared: for a background sort, capture
    /// `sortSnapshot()`, sort that value, then `apply(_:)` the plan here.
    mutating func sort(using comparators: [KeyPathComparator<ArchiveNode>]) {
        apply(sortSnapshot().sorted(using: comparators))
    }

    func isSorted(by comparators: [KeyPathComparator<ArchiveNode>]) -> Bool {
        rootOrder == comparators && childOrder.comparators == comparators
    }

    /// Copies every multi-child child list as a value so sorting never touches
    /// the live nodes off the actor that owns them.
    func sortSnapshot() -> ArchiveTreeSortSnapshot {
        var childrenByFolder: [Int: [ArchiveNode]] = [:]
        for node in allNodes where node.isDirectory && node.children.count > 1 {
            childrenByFolder[node.id] = node.children
        }
        return ArchiveTreeSortSnapshot(roots: roots, childrenByFolder: childrenByFolder)
    }

    /// Writes a completed sort plan back onto the live nodes. Call on the actor
    /// that owns the tree, after checking the plan still belongs to the order.
    mutating func apply(_ plan: ArchiveTreeSortPlan) {
        var childTotal = plan.roots.count
        for node in allNodes where node.isDirectory {
            guard let children = plan.childrenByFolder[node.id] else {
                childTotal += node.children.count
                continue
            }
            childTotal += children.count
            node.children = children
        }
        roots = plan.roots
        rootOrder = plan.comparators
        childOrder.comparators = plan.comparators
        assert(childTotal == allNodes.count, "ArchiveTree.apply(_:); sorting must never drop a node")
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

    /// The selected nodes without those a selected folder brings along, by
    /// path the way the Finder orders names: what a drag or a copy carries.
    func topmost(of selection: Set<ArchiveNode.ID>) -> [ArchiveNode] {
        withoutDescendants(selection.compactMap { nodesByID[$0] }, selectedIDs: selection)
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// The first `limit` selected files, in the tree's own order.
    func files(in selection: Set<ArchiveNode.ID>, limit: Int) -> [ArchiveNode] {
        // Select All finds its first files at once by walking the tree; for
        // a few rows, looking those up beats passing every other node.
        guard selection.count < allNodes.count / 16 else {
            return Array(allNodes.lazy.filter { !$0.isDirectory && selection.contains($0.id) }.prefix(limit))
        }
        return Array(
            selection.lazy.compactMap { nodesByID[$0] }.filter { !$0.isDirectory }
                .sorted { $0.subtreeRange.lowerBound < $1.subtreeRange.lowerBound }
                .prefix(limit))
    }

    /// Everything in the folder that holds `node`, itself included. By path
    /// rather than by `parent`, so a node from before an edit still works.
    func siblings(of node: ArchiveNode) -> [ArchiveNode] {
        let parent = (node.path as NSString).deletingLastPathComponent
        return parent.isEmpty ? roots : folder(at: parent)?.children ?? []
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
            bytes = bytes.addingSaturated(node.size ?? 0)
        }
        assert(files <= fileCount && bytes <= totalSize, "ArchiveTree.summary(of:); selection exceeds archive")
        return (files, bytes)
    }
}

/// A read-only copy of the tree's child lists, captured where the tree lives.
nonisolated struct ArchiveTreeSortSnapshot: Sendable {
    let roots: [ArchiveNode]
    let childrenByFolder: [Int: [ArchiveNode]]

    /// Sorts the copied lists off the main actor; shared nodes are never touched.
    func sorted(using comparators: [KeyPathComparator<ArchiveNode>]) -> ArchiveTreeSortPlan {
        let lessThan = ArchiveNode.makeLessThan(comparators: comparators)
        func foldersFirst(_ a: ArchiveNode, _ b: ArchiveNode) -> Bool {
            a.isDirectory != b.isDirectory ? a.isDirectory : lessThan(a, b)
        }
        // Stored order is often already sorted; the adjacent check exits at the first inversion.
        func sortedChildren(_ kids: [ArchiveNode]) -> [ArchiveNode] {
            guard
                kids.count > 1,
                !kids.indices.dropFirst().allSatisfy({ !foldersFirst(kids[$0], kids[$0 - 1]) })
            else { return kids }
            return kids.sorted(by: foldersFirst)
        }
        var sortedByFolder: [Int: [ArchiveNode]] = [:]
        sortedByFolder.reserveCapacity(childrenByFolder.count)
        for (id, kids) in childrenByFolder {
            sortedByFolder[id] = sortedChildren(kids)
        }
        return ArchiveTreeSortPlan(
            comparators: comparators, roots: sortedChildren(roots), childrenByFolder: sortedByFolder)
    }
}

/// The child order a sort produced, ready to apply on the owner's actor.
nonisolated struct ArchiveTreeSortPlan: Sendable {
    let comparators: [KeyPathComparator<ArchiveNode>]
    let roots: [ArchiveNode]
    let childrenByFolder: [Int: [ArchiveNode]]
}
