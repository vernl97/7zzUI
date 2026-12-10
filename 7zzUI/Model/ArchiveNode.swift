//
//  ArchiveNode.swift
//  7zzUI
//
//  One row of the browser: an entry, or a folder the archive implies.
//

import Foundation
import SevenZipKit
import UniformTypeIdentifiers

/// One row of the browser: an entry, or a folder the archive implies.
///
/// A class, because a table row needs a stable identity and a folder needs
/// to point at its children without copying them. Everything but `children`
/// is fixed at build time; `children` is only reordered, and only on the main
/// actor, by `ArchiveTree.sort`.
nonisolated final class ArchiveNode: Identifiable, @unchecked Sendable {
    /// Unique within one tree, and nothing more.
    let id: Int
    let name: String
    /// '/'-joined path from the archive root, normalised: no `./`, no empty
    /// components. What the browser shows in search results.
    let path: String
    let isDirectory: Bool
    /// The archive's own entry. `nil` for a folder only implied by the paths
    /// under it.
    let record: EntryRecord?
    var children: [ArchiveNode] = []

    /// A folder's figures cover everything beneath it.
    var size: UInt64?
    var packedSize: UInt64?
    /// Files beneath a folder, recursively; 1 for a file.
    var fileCount = 0

    init(id: Int, name: String, path: String, isDirectory: Bool, record: EntryRecord?) {
        self.id = id
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.record = record
    }

    var isEncrypted: Bool { record?.isEncrypted ?? false }
    var isSymbolicLink: Bool { record?.isSymbolicLink ?? false }
    var modified: Date? { record?.modified }
    var method: String { record?.method ?? "" }
    var checksum: UInt32? { record?.checksum }
    var posixPermissions: UInt16? { record?.posixPermissions }

    /// `packed / size`; `nil` when either is unknown or the node is empty.
    var ratio: Double? {
        guard let size, let packedSize, size > 0 else { return nil }
        return Double(packedSize) / Double(size)
    }

    /// What `Table`'s outline asks for: `nil` makes a leaf, `[]` an empty
    /// folder with a disclosure triangle.
    var outlineChildren: [ArchiveNode]? { isDirectory ? children : nil }

    /// The node and everything below it, depth first.
    var subtree: [ArchiveNode] {
        var result: [ArchiveNode] = [self]
        var index = 0
        while index < result.count {
            result.append(contentsOf: result[index].children)
            index += 1
        }
        return result
    }

    // MARK: Sort keys
    //
    // Table sorts through key paths to Comparable values, and Optional is
    // not one. Unknown sorts before every known value.

    var sortSize: UInt64 { size ?? 0 }
    var sortPackedSize: UInt64 { packedSize ?? 0 }
    var sortRatio: Double { ratio ?? -1 }
    var sortModified: Date { modified ?? .distantPast }
    var sortChecksum: UInt32 { checksum ?? 0 }
    var sortPermissions: UInt16 { posixPermissions ?? 0 }
}
