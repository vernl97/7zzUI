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

    /// How deep the tree may go before the remaining path is collapsed into
    /// one name, and how many nodes it may hold.
    public static let maximumDepth = 64
    public static let maximumNodes = ArchivePreview.maximumRows * maximumDepth + 1

    public private(set) var nodes: [Node]

    /// The tree's root. It is always node zero and is never rendered itself.
    public var rootIndex: Int { 0 }

    public init(
        entries: [ArchivePreviewEntry],
        maximumDepth: Int = ArchivePreviewTree.maximumDepth,
        maximumNodes: Int = ArchivePreviewTree.maximumNodes
    ) {
        let depthCap = max(1, maximumDepth)
        let nodeCap = max(1, maximumNodes)
        var nodes: [Node] = [
            Node(
                name: "", isDirectory: true, size: nil, modificationDate: nil, isEncrypted: false,
                children: [], fileCount: 0, totalSize: 0)
        ]
        var childrenByName: [[String: Int]] = [[:]]

        for entry in entries {
            let components = entry.path.split(separator: "/", omittingEmptySubsequences: true)
            guard !components.isEmpty else { continue }
            let startCount = nodes.count
            var created: [(parent: Int, index: Int, name: String)] = []
            var parent = 0
            var failed = false
            var offset = 0
            while offset < components.count {
                let isLeaf: Bool
                let name: String
                if offset >= depthCap - 1 && offset < components.count - 1 {
                    name = components[offset...].joined(separator: "/")
                    isLeaf = true
                } else {
                    name = String(components[offset])
                    isLeaf = offset == components.count - 1
                }

                let node: Int
                if let existing = childrenByName[parent][name] {
                    node = existing
                } else {
                    if nodes.count >= nodeCap {
                        failed = true
                        break
                    }
                    node = nodes.count
                    nodes.append(
                        Node(
                            name: name, isDirectory: !isLeaf || entry.isDirectory, size: nil,
                            modificationDate: nil, isEncrypted: false, children: [], fileCount: 0,
                            totalSize: 0))
                    childrenByName.append([:])
                    nodes[parent].children.append(node)
                    childrenByName[parent][name] = node
                    created.append((parent, node, name))
                }

                if isLeaf {
                    nodes[node].isDirectory = entry.isDirectory
                    nodes[node].size = entry.size
                    nodes[node].modificationDate = entry.modificationDate
                    nodes[node].isEncrypted = entry.isEncrypted
                    break
                }
                nodes[node].isDirectory = true
                parent = node
                offset += 1
            }

            if failed {
                for item in created.reversed() {
                    if nodes[item.parent].children.last == item.index {
                        nodes[item.parent].children.removeLast()
                    } else {
                        nodes[item.parent].children.removeAll { $0 == item.index }
                    }
                    childrenByName[item.parent].removeValue(forKey: item.name)
                }
                nodes.removeLast(nodes.count - startCount)
                childrenByName.removeLast(childrenByName.count - startCount)
            }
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
