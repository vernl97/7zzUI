//
//  ArchiveTree.swift
//  7zzUI
//
//  An archive's flat entry list, as the folder tree a person expects to see.
//

import Foundation
import SevenZipKit
import UniformTypeIdentifiers

nonisolated struct ArchiveTree: Sendable {
    /// The top level, in the current sort order.
    private(set) var roots: [ArchiveNode]
    /// Every node, depth first, so each folder's descendants are its `subtreeRange`.
    let allNodes: [ArchiveNode]

    let fileCount: Int
    let folderCount: Int
    let totalSize: UInt64
    let totalPackedSize: UInt64?

    private let nodesByID: [Int: ArchiveNode]
    private let foldersByPath: [String: ArchiveNode]
    init(entries: [SZKArchiveEntry]) {
        self.init(records: entries.map(EntryRecord.init))
    }
    init(records: [EntryRecord]) {
        var nextID = 1
        // Folders by normalised path; "" is the root, which is never shown.
        let root = ArchiveNode(id: 0, name: "", path: "", isDirectory: true, record: nil)
        var folders: [String: ArchiveNode] = ["": root]
        // Folders invented for a path, which a later explicit entry replaces.
        var implied: Set<ObjectIdentifier> = []
        // Child folders per folder by component: one hit per component, no re-joining.
        var childFolders: [ObjectIdentifier: [Substring: ArchiveNode]] = [:]

        func childFolder(of component: Substring, under parent: ArchiveNode) -> ArchiveNode {
            let parentID = ObjectIdentifier(parent)
            if let existing = childFolders[parentID]?[component] { return existing }
            let name = String(component)
            let path = parent.path.isEmpty ? name : "\(parent.path)/\(name)"
            let node = ArchiveNode(id: nextID, name: name, path: path, isDirectory: true, record: nil)
            nextID += 1
            node.parent = parent
            parent.children.append(node)
            childFolders[parentID, default: [:]][component] = node
            folders[path] = node
            implied.insert(ObjectIdentifier(node))
            return node
        }

        @discardableResult
        func fileNode(_ record: EntryRecord, name: String, path: String, under parent: ArchiveNode) -> ArchiveNode {
            let node = ArchiveNode(id: nextID, name: name, path: path, isDirectory: false, record: record)
            nextID += 1
            node.parent = parent
            (node.size, node.packedSize, node.fileCount) = (record.size, record.packedSize, 1)
            parent.children.append(node)
            return node
        }
        for record in records {
            // Components off the string, one held back: a folder once a later component exists.
            var parent = root
            var pending: (String.Index, String.Index)?
            let utf8 = record.path.utf8
            var scan = utf8.startIndex
            while scan < utf8.endIndex {
                while scan < utf8.endIndex && utf8[scan] == 47 { scan = utf8.index(after: scan) }
                if scan >= utf8.endIndex { break }
                let start = scan
                while scan < utf8.endIndex && utf8[scan] != 47 { scan = utf8.index(after: scan) }
                if record.path[start..<scan] == "." { continue }
                if let pending { parent = childFolder(of: record.path[pending.0..<pending.1], under: parent) }
                pending = (start, scan)
            }
            guard let pending else {
                // No stored name (a gzip, say) still has contents, unless a root folder.
                guard !record.isDirectory else { continue }
                let name = String(localized: "(unnamed)")
                fileNode(record, name: name, path: name, under: root)
                continue
            }
            let last = record.path[pending.0..<pending.1]
            let name = String(last)
            if record.isDirectory {
                let parentID = ObjectIdentifier(parent)
                let existing = childFolders[parentID]?[last]
                if let existing, !implied.contains(ObjectIdentifier(existing)) {
                    // The same folder listed twice. The first one stands.
                    continue
                }
                let path = existing?.path ?? (parent.path.isEmpty ? name : "\(parent.path)/\(name)")
                let node = ArchiveNode(id: nextID, name: name, path: path, isDirectory: true, record: record)
                nextID += 1
                node.parent = parent
                if let placeholder = existing {
                    // Invented for an earlier child; now named. Keep children, take entry.
                    node.children = placeholder.children
                    for child in node.children { child.parent = node }
                    if let position = parent.children.firstIndex(where: { $0 === placeholder }) {
                        parent.children.remove(at: position)
                    }
                    implied.remove(ObjectIdentifier(placeholder))
                    if let moved = childFolders.removeValue(forKey: ObjectIdentifier(placeholder)) {
                        childFolders[ObjectIdentifier(node)] = moved
                    }
                }
                parent.children.append(node)
                childFolders[parentID, default: [:]][last] = node
                folders[path] = node
            } else {
                // Files are never merged: a tar can hold the same path twice, both real.
                let path = parent.path.isEmpty ? name : "\(parent.path)/\(name)"
                fileNode(record, name: name, path: path, under: parent)
            }
        }
        var ordered: [ArchiveNode] = []
        ordered.reserveCapacity(records.count)
        var stack: [ArchiveNode] = []
        for child in root.children.reversed() { stack.append(child) }
        while let node = stack.popLast() {
            ordered.append(node)
            for child in node.children.reversed() { stack.append(child) }
        }
        // Folder totals bottom-up: reverse preorder visits children first.
        func aggregate(_ node: ArchiveNode) -> (files: Int, size: UInt64, packed: UInt64?, subtreeCount: Int) {
            var files = 0
            var size: UInt64 = 0
            var packed: UInt64? = 0
            var subtreeCount = 1
            for child in node.children {
                files += child.fileCount
                size += child.size ?? 0
                subtreeCount += child.subtreeRange.count
                // Known only if every child reports one; a partial sum lies.
                packed = packed.flatMap { sum in child.packedSize.map { sum + $0 } }
            }
            return (files, size, packed, subtreeCount)
        }
        var foldersTotal = 0
        for position in ordered.indices.reversed() {
            let node = ordered[position]
            node.subtreeRange = position..<(position + 1)
            guard node.isDirectory else { continue }
            foldersTotal += 1
            let total = aggregate(node)
            (node.fileCount, node.size, node.packedSize, node.subtreeRange) =
                (total.files, total.size, total.packed, position..<(position + total.subtreeCount))
        }
        let rootTotal = aggregate(root)
        (root.fileCount, root.size, root.packedSize) = (rootTotal.files, rootTotal.size, rootTotal.packed)
        root.subtreeRange = 0..<ordered.count

        allNodes = ordered
        roots = root.children
        var byID: [Int: ArchiveNode] = [:]
        byID.reserveCapacity(ordered.count)
        for node in ordered { byID[node.id] = node }
        nodesByID = byID
        folders[""] = nil
        foldersByPath = folders
        (fileCount, folderCount, totalSize, totalPackedSize) =
            (root.fileCount, foldersTotal, root.size ?? 0, root.packedSize)

        // One lightweight invariant pass; the old cross-checks cost more than the build in Debug.
        #if DEBUG
            var consistent = nodesByID.count == allNodes.count && foldersByPath.count == folderCount
            var countedFiles = 0
            var countedFolders = 0
            var countedBytes: UInt64 = 0
            var hasUnpackedFile = false
            for node in allNodes {
                if node.name.isEmpty || node.name.utf8.contains(47) { consistent = false }
                countedFolders += node.isDirectory ? 1 : 0
                countedFiles += node.isDirectory ? 0 : 1
                if !node.isDirectory {
                    countedBytes += node.size ?? 0
                    if node.packedSize == nil { hasUnpackedFile = true }
                    if !node.children.isEmpty { consistent = false }
                }
                if node.isDirectory && foldersByPath[node.path] !== node { consistent = false }
            }
            consistent =
                consistent && countedFiles == fileCount && countedFolders == folderCount
                && countedBytes == totalSize && (totalPackedSize == nil) == hasUnpackedFile
            assert(consistent, "ArchiveTree.init(records:); tree invariants violated")
        #endif
    }

    /// Per component of `path`: split on `/`, empties dropped, `.` kept out; slices, no copies.
    private static func forEachComponent(of path: String, body: (Substring) -> Void) {
        for component in path.split(separator: "/", omittingEmptySubsequences: true) where component != "." {
            body(component)
        }
    }

    /// `./a//b/` → `["a", "b"]`, materialised from `forEachComponent(of:body:)`.
    static func components(of path: String) -> [String] {
        var components: [String] = []
        forEachComponent(of: path) { components.append(String($0)) }
        return components
    }

    func node(_ id: ArchiveNode.ID) -> ArchiveNode? { nodesByID[id] }

    /// The folder at a normalised path, as `ArchiveNode.path` spells it.
    func folder(at path: String) -> ArchiveNode? { foldersByPath[path] }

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
