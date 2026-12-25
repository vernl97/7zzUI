import Foundation
import SevenZipCore
import SevenZipKit

nonisolated extension ArchiveTree {
    // MARK: - Sorting
    /// Reorders every level in place; folders stay above files (no filtered copies).
    /// Main actor only when the tree is shared: for a background sort, capture
    /// `sortSnapshot()`, sort that value, then `apply(_:)` the plan here.
    mutating func sort(using comparators: [KeyPathComparator<ArchiveNode>]) {
        guard let plan = sortSnapshot().sorted(using: comparators) else { return }
        apply(plan)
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
    /// Gives up, with nothing, once `isCancelled` says the answer is no longer wanted.
    func matches(
        _ query: String, filter: EntryFilter, comparators: [KeyPathComparator<ArchiveNode>],
        isCancelled: () -> Bool = { false }
    ) -> [ArchiveNode] {
        let foldedQuery = ArchiveNode.foldedSearchString(query.trimmingCharacters(in: .whitespaces))
        var found: [ArchiveNode]
        if foldedQuery.isEmpty, filter == .everything {
            found = allNodes
        } else {
            found = []
            var extensionVerdicts: [String: Bool] = [:]
            for (position, node) in allNodes.enumerated() {
                if position.isMultiple(of: CancellableSort.stride), isCancelled() { return [] }
                if filter != .everything, !filter.admits(node, extensionVerdicts: &extensionVerdicts) { continue }
                if !foldedQuery.isEmpty, !node.searchName.contains(foldedQuery) { continue }
                found.append(node)
            }
        }
        let lessThan =
            comparators.isEmpty
            ? ArchiveNode.pathLessThan : ArchiveNode.makeLessThan(comparators: comparators)
        return CancellableSort.sorted(found, by: lessThan, isCancelled: isCancelled) ?? []
    }

    // MARK: - Selection
    /// The selected nodes in tree order, without those a selected folder
    /// brings along. A folder's descendants are the `subtreeRange` behind it,
    /// so one position to skip to replaces a walk up every node's parents.
    private func forEachTopmost(of selection: Set<ArchiveNode.ID>, _ body: (ArchiveNode) -> Void) {
        var covered = 0
        func visit(_ node: ArchiveNode) {
            guard node.subtreeRange.lowerBound >= covered else { return }
            covered = node.subtreeRange.upperBound
            body(node)
        }
        // As in `files(in:limit:)`: a few rows are looked up and put in order,
        // a large selection is met on the way through the tree.
        guard selection.count >= allNodes.count / 16 else {
            selection.compactMap { nodesByID[$0] }
                .sorted { $0.subtreeRange.lowerBound < $1.subtreeRange.lowerBound }
                .forEach(visit)
            return
        }
        var position = 0
        while position < allNodes.count {
            let node = allNodes[position]
            position += 1
            guard selection.contains(node.id) else { continue }
            visit(node)
            position = covered
        }
    }

    /// The selected nodes without those a selected folder brings along, by
    /// path the way the Finder orders names: what a drag or a copy carries.
    func topmost(of selection: Set<ArchiveNode.ID>) -> [ArchiveNode] {
        var nodes: [ArchiveNode] = []
        forEachTopmost(of: selection) { nodes.append($0) }
        return nodes.sorted(by: ArchiveNode.pathLessThan)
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
    func entryIndexes(for selection: Set<ArchiveNode.ID>) -> IndexSet {
        var indexes: [Int] = []
        forEachTopmost(of: selection) { node in
            for member in allNodes[node.subtreeRange] {
                if let index = member.record?.index { indexes.append(index) }
            }
        }
        return Self.indexSet(of: indexes)
    }

    /// Whole runs in ascending order, so each one lands at the end of the set:
    /// single indexes in tree order shift its ranges on every insertion.
    private static func indexSet(of indexes: [Int]) -> IndexSet {
        var result = IndexSet()
        let ascending = indexes.sorted()
        guard var start = ascending.first else { return result }
        var end = start
        for index in ascending.dropFirst() where index > end {
            if index > end + 1 {
                result.insert(integersIn: start...end)
                start = index
            }
            end = index
        }
        result.insert(integersIn: start...end)
        return result
    }

    /// The new path of every entry that moves when `node` becomes `newPath`,
    /// by entry index. Empty for a node from before an edit: its indexes may
    /// name other entries by now.
    func renames(of node: ArchiveNode, to newPath: String) -> [Int: String] {
        guard nodesByID[node.id] === node else { return [:] }
        var renames: [Int: String] = [:]
        for member in allNodes[node.subtreeRange] {
            guard let index = member.record?.index else { continue }
            renames[index] = newPath + member.path.dropFirst(node.path.count)
        }
        return renames
    }

    /// Files/bytes a selection covers, counting a folder's contents once even if also selected inside it.
    func summary(of selection: Set<ArchiveNode.ID>) -> (files: Int, bytes: UInt64) {
        var files = 0
        var bytes: UInt64 = 0
        forEachTopmost(of: selection) { node in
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
    /// `nil` once `isCancelled` says so: half a plan must not be applied.
    func sorted(
        using comparators: [KeyPathComparator<ArchiveNode>], isCancelled: () -> Bool = { false }
    ) -> ArchiveTreeSortPlan? {
        let lessThan = ArchiveNode.makeLessThan(comparators: comparators)
        func foldersFirst(_ a: ArchiveNode, _ b: ArchiveNode) -> Bool {
            a.isDirectory != b.isDirectory ? a.isDirectory : lessThan(a, b)
        }
        var sortedByFolder: [Int: [ArchiveNode]] = [:]
        sortedByFolder.reserveCapacity(childrenByFolder.count)
        for (id, kids) in childrenByFolder {
            guard let sorted = CancellableSort.sorted(kids, by: foldersFirst, isCancelled: isCancelled)
            else { return nil }
            sortedByFolder[id] = sorted
        }
        guard let sortedRoots = CancellableSort.sorted(roots, by: foldersFirst, isCancelled: isCancelled)
        else { return nil }
        return ArchiveTreeSortPlan(
            comparators: comparators, roots: sortedRoots, childrenByFolder: sortedByFolder)
    }
}

/// A sort that can be given up part way: typing and header clicks replace one
/// another faster than a large archive sorts.
private nonisolated enum CancellableSort {
    /// Nodes or comparisons between two looks at `isCancelled`.
    static let stride = 2048
    private struct Stopped: Error {}

    static func sorted(
        _ nodes: [ArchiveNode], by lessThan: (ArchiveNode, ArchiveNode) -> Bool, isCancelled: () -> Bool
    ) -> [ArchiveNode]? {
        if isCancelled() { return nil }
        // Stored order is often already sorted; the adjacent check exits at the first inversion.
        guard !nodes.indices.dropFirst().allSatisfy({ !lessThan(nodes[$0], nodes[$0 - 1]) }) else { return nodes }
        var comparisons = 0
        return try? nodes.sorted { a, b in
            comparisons += 1
            if comparisons.isMultiple(of: stride), isCancelled() { throw Stopped() }
            return lessThan(a, b)
        }
    }
}

/// The child order a sort produced, ready to apply on the owner's actor.
nonisolated struct ArchiveTreeSortPlan: Sendable {
    let comparators: [KeyPathComparator<ArchiveNode>]
    let roots: [ArchiveNode]
    let childrenByFolder: [Int: [ArchiveNode]]
}
