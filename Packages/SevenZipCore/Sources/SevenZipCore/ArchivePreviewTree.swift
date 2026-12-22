//
//  ArchivePreviewTree.swift
//  SevenZipCore
//
//  A flat folder tree for the Quick Look preview page. Nodes live in one
//  array and refer to children by index, so a deeply nested path neither
//  recurses while rendering nor while freeing.
//

import Foundation

/// The folder tree shown by the preview page.
public struct ArchivePreviewTree: Sendable {
    public struct Node: Sendable, Equatable {
        public let name: String
        public internal(set) var isDirectory: Bool
        public internal(set) var size: UInt64?
        public internal(set) var modificationDate: Date?
        public internal(set) var isEncrypted: Bool
        public internal(set) var children: [Int]
        public internal(set) var fileCount: Int
        public internal(set) var totalSize: UInt64
    }

    /// How deep folders may nest, and how many the page may hold. Past either
    /// limit the rest of a path becomes one row named after all of it, so a
    /// crafted archive cannot blow up the page and no entry goes missing.
    public static let maximumDepth = 64
    public static let maximumFolders = 4_000

    public private(set) var nodes: [Node]

    /// The tree's root. It is always node zero and is never rendered itself.
    public var rootIndex: Int { 0 }

    public init(
        entries: [ArchivePreviewEntry],
        maximumDepth: Int = ArchivePreviewTree.maximumDepth,
        maximumFolders: Int = ArchivePreviewTree.maximumFolders
    ) {
        var nodes: [Node] = [
            Node(
                name: "", isDirectory: true, size: nil, modificationDate: nil, isEncrypted: false,
                children: [], fileCount: 0, totalSize: 0)
        ]
        var childrenByName: [[String: Int]] = [[:]]
        var folders = 0

        /// The child of `parent` with this name, made when there is none yet.
        func child(_ name: String, of parent: Int) -> Int {
            if let existing = childrenByName[parent][name] { return existing }
            let node = nodes.count
            nodes.append(
                Node(
                    name: name, isDirectory: false, size: nil, modificationDate: nil,
                    isEncrypted: false, children: [], fileCount: 0, totalSize: 0))
            childrenByName.append([:])
            nodes[parent].children.append(node)
            childrenByName[parent][name] = node
            return node
        }

        for entry in entries {
            // `/` never reaches a name, except in a path cut short below.
            var rest = entry.path.split(separator: "/", omittingEmptySubsequences: true)[...]
            guard !rest.isEmpty else { continue }
            var parent = 0
            var depth = 1
            while rest.count > 1, depth < maximumDepth {
                let name = String(rest[rest.startIndex])
                let isNew = childrenByName[parent][name] == nil
                if isNew, folders >= maximumFolders { break }
                folders += isNew ? 1 : 0
                parent = child(name, of: parent)
                nodes[parent].isDirectory = true
                rest.removeFirst()
                depth += 1
            }
            let leaf = child(rest.joined(separator: "/"), of: parent)
            nodes[leaf].isDirectory = entry.isDirectory
            nodes[leaf].size = entry.size
            nodes[leaf].modificationDate = entry.modificationDate
            nodes[leaf].isEncrypted = entry.isEncrypted
        }

        // Every child has a larger index than its parent, so one reverse pass
        // totals each folder from the children already computed.
        for index in stride(from: nodes.count - 1, through: 0, by: -1) {
            if nodes[index].isDirectory {
                var count = 0
                var size: UInt64 = 0
                for child in nodes[index].children {
                    count += nodes[child].fileCount
                    let (sum, overflow) = size.addingReportingOverflow(nodes[child].totalSize)
                    size = overflow ? UInt64.max : sum
                }
                nodes[index].fileCount = count
                nodes[index].totalSize = size
            } else {
                nodes[index].fileCount = 1
                nodes[index].totalSize = nodes[index].size ?? 0
            }
        }
        self.nodes = nodes
    }
}
