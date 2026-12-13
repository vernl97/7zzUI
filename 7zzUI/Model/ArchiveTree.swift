//
//  ArchiveTree.swift
//  7zzUI
//
//  An archive's flat entry list, as the folder tree a person expects to see.
//
//  Archives do not store a tree. They store paths — `a/b/c.txt` — and very
//  often not the folders along the way: a zip made by a script may hold
//  `a/b/c.txt` without ever mentioning `a` or `a/b`. So the folders here are
//  partly the archive's and partly ours, and the difference matters when
//  extracting: a synthesised folder has no entry index to hand the engine,
//  only the entries under it.
//

import Foundation
import SevenZipKit
import UniformTypeIdentifiers

nonisolated struct ArchiveTree: Sendable {
    /// The top level, in the current sort order.
    private(set) var roots: [ArchiveNode]
    /// Every node, depth first in build order. Search walks this.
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
        var nextID = 0
        func makeID() -> Int {
            defer { nextID += 1 }
            return nextID
        }

        // Folders by normalised path; "" is the root, which is never shown.
        let root = ArchiveNode(id: makeID(), name: "", path: "", isDirectory: true, record: nil)
        var folders: [String: ArchiveNode] = ["": root]
        // Folders we invented on the way to a path, which a later explicit
        // entry for the same folder should replace.
        var implied: Set<String> = []

        func folder(at components: ArraySlice<String>) -> ArchiveNode {
            let path = components.joined(separator: "/")
            if let existing = folders[path] { return existing }
            let parent = folder(at: components.dropLast())
            let node = ArchiveNode(
                id: makeID(), name: components.last ?? "", path: path,
                isDirectory: true, record: nil)
            parent.children.append(node)
            folders[path] = node
            implied.insert(path)
            return node
        }

        for record in records {
            var components = Self.components(of: record.path)
            if components.isEmpty {
                // A gzip with no stored name, say. It still has contents.
                guard !record.isDirectory else { continue }
                components = [String(localized: "(unnamed)")]
            }
            let path = components.joined(separator: "/")
            let parent = folder(at: components.dropLast())

            if record.isDirectory {
                if folders[path] != nil, !implied.contains(path) {
                    // The same folder listed twice. The first one stands.
                    continue
                }
                let node = ArchiveNode(
                    id: makeID(), name: components.last!, path: path,
                    isDirectory: true, record: record)
                if let placeholder = folders[path] {
                    // We invented this folder for an earlier child; the
                    // archive has now named it. Keep the children, take the
                    // entry.
                    node.children = placeholder.children
                    parent.children.removeAll { $0 === placeholder }
                    implied.remove(path)
                }
                parent.children.append(node)
                folders[path] = node
            } else {
                // Files are never merged. A tar can hold the same path twice,
                // and both are real: extracting one or the other differs.
                let node = ArchiveNode(
                    id: makeID(), name: components.last!, path: path,
                    isDirectory: false, record: record)
                node.size = record.size
                node.packedSize = record.packedSize
                node.fileCount = 1
                parent.children.append(node)
            }
        }

        // Folder totals, bottom up. A folder's packed size is only known if
        // every file under it reports one: a partial sum would be a lie.
        func total(_ node: ArchiveNode) {
            guard node.isDirectory else { return }
            var size: UInt64 = 0
            var packed: UInt64? = 0
            var files = 0
            for child in node.children {
                total(child)
                size += child.size ?? 0
                // An empty folder totals 0, not nil, so it does not spoil this.
                packed = packed.flatMap { sum in child.packedSize.map { sum + $0 } }
                files += child.fileCount
            }
            node.size = size
            node.packedSize = packed
            node.fileCount = files
        }
        total(root)

        let everything = Array(root.subtree.dropFirst())
        allNodes = everything
        roots = root.children
        nodesByID = Dictionary(uniqueKeysWithValues: everything.map { ($0.id, $0) })
        folders[""] = nil
        foldersByPath = folders
        fileCount = root.fileCount
        folderCount = everything.count(where: \.isDirectory)
        totalSize = root.size ?? 0
        totalPackedSize = root.packedSize

        // Cross-checks computed independently of the totals above: the
        // recursive folder sums and the flat node list every lookup,
        // selection and search walks must describe the same tree.
        assert(
            Set(allNodes.map(\.id)).count == allNodes.count,
            "ArchiveTree.init(records:); IDs must be unique or lookup by ID returns the wrong node")
        assert(
            nodesByID.count == allNodes.count && allNodes.allSatisfy { nodesByID[$0.id] === $0 },
            "ArchiveTree.init(records:); every node must be reachable by ID as the node the tree holds")
        assert(
            allNodes.count == fileCount + folderCount,
            "ArchiveTree.init(records:); every node is a file or a folder, however fileCount was totalled")
        assert(
            totalSize == allNodes.reduce(UInt64(0)) { $0 + ($1.isDirectory ? 0 : $1.size ?? 0) },
            "ArchiveTree.init(records:); the recursive total must match the files themselves")
        assert(
            (totalPackedSize == nil)
                == allNodes.contains { !$0.isDirectory && $0.packedSize == nil },
            "ArchiveTree.init(records:); a packed total is known only when every file reports one")
        assert(
            foldersByPath.allSatisfy {
                $0.key == $0.value.path && $0.value.isDirectory && nodesByID[$0.value.id] === $0.value
            },
            "ArchiveTree.init(records:); folder(at:) must return the folder held in the tree, under its own path")
        for node in allNodes where node.isDirectory {
            assert(
                node.children.allSatisfy { $0.path == "\(node.path)/\($0.name)" },
                "ArchiveTree.init(records:); a child's path must extend its folder's path by the child's name")
        }
        assert(
            allNodes.allSatisfy { $0.isDirectory || $0.children.isEmpty },
            "ArchiveTree.init(records:); only folders have children")
        assert(
            allNodes.allSatisfy { !$0.name.isEmpty && !$0.name.contains("/") },
            "ArchiveTree.init(records:); a node's name is one path component")
        assert(
            allNodes.allSatisfy { Self.components(of: $0.path).joined(separator: "/") == $0.path },
            "ArchiveTree.init(records:); node paths are normalised, with no empty or dot components")
    }

    /// `./a//b/` → `["a", "b"]`. Backslashes are left alone: on a Mac they
    /// are a legal character in a name, and 7-Zip has already turned Windows
    /// separators into slashes where the format says they are separators.
    static func components(of path: String) -> [String] {
        let components =
            path.split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { $0 != "." }
        assert(
            components.allSatisfy { !$0.isEmpty && $0 != "." && !$0.contains("/") },
            "ArchiveTree.components(of: \(path)); normalised components carry no empty, dot or separator part for nodes to inherit"
        )
        return components
    }

    func node(_ id: ArchiveNode.ID) -> ArchiveNode? { nodesByID[id] }

    /// The folder at a normalised path, as `ArchiveNode.path` spells it.
    func folder(at path: String) -> ArchiveNode? { foldersByPath[path] }

    // MARK: - Sorting

    /// Reorders every level in place. Folders stay above files whatever the
    /// column, the way the Finder's list view keeps them when asked to.
    mutating func sort(using comparators: [KeyPathComparator<ArchiveNode>]) {
        func ordered(_ nodes: [ArchiveNode]) -> [ArchiveNode] {
            let sorted =
                comparators.isEmpty
                ? nodes.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                : nodes.sorted(using: comparators)
            let ordered = sorted.filter(\.isDirectory) + sorted.filter { !$0.isDirectory }
            assert(
                ordered.prefix(while: \.isDirectory).count == ordered.count(where: \.isDirectory),
                "ArchiveTree.sort(using:); folders stay above files at every level")
            return ordered
        }
        for node in allNodes where node.isDirectory {
            node.children = ordered(node.children)
        }
        roots = ordered(roots)
        assert(
            roots.count + allNodes.reduce(0) { $0 + $1.children.count } == allNodes.count,
            "ArchiveTree.sort(using:); sorting reorders children and must never drop, duplicate or reparent a node")
    }

    // MARK: - Searching

    /// Files and folders whose name contains `query`, ignoring case and
    /// accents, that also pass `filter`. A flat list in `comparators` order:
    /// a match deep in the tree is no use if you have to go and find it.
    func matches(
        _ query: String, filter: EntryFilter,
        comparators: [KeyPathComparator<ArchiveNode>]
    ) -> [ArchiveNode] {
        let query = query.trimmingCharacters(in: .whitespaces)
        let found = allNodes.filter { node in
            if filter != .everything, !filter.admits(node) { return false }
            guard !query.isEmpty else { return true }
            return node.name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        return comparators.isEmpty
            ? found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            : found.sorted(using: comparators)
    }

    // MARK: - Selection

    /// The entry indexes a selection stands for: each node's own entry, and
    /// every entry beneath a selected folder. The engine extracts by index
    /// and nothing else, so selecting a folder has to mean its contents.
    func entryIndexes(for selection: some Sequence<ArchiveNode.ID>) -> IndexSet {
        var indexes = IndexSet()
        for id in selection {
            guard let node = nodesByID[id] else { continue }
            for member in node.subtree {
                if let index = member.record?.index { indexes.insert(index) }
            }
        }
        return indexes
    }

    /// Files and folders a selection covers, counting a folder's contents
    /// once even when the folder and something inside it are both selected.
    func summary(of selection: Set<ArchiveNode.ID>) -> (files: Int, bytes: UInt64) {
        var seen = Set<Int>()
        var files = 0
        var bytes: UInt64 = 0
        for id in selection {
            guard let node = nodesByID[id] else { continue }
            for member in node.subtree where !member.isDirectory && seen.insert(member.id).inserted {
                files += 1
                bytes += member.size ?? 0
            }
        }
        assert(
            files <= fileCount && bytes <= totalSize,
            "ArchiveTree.summary(of:); counting each file once, a selection cannot exceed the archive")
        return (files, bytes)
    }
}
