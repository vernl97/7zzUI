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
/// A class, because a table row needs stable identity and a folder needs to point at
/// its children without copying them. All but `children` is fixed at build time.
nonisolated final class ArchiveNode: Identifiable, @unchecked Sendable {
    /// Unique within one tree, and nothing more.
    let id: Int
    let name: String
    /// '/'-joined path from the archive root, normalised. What search shows.
    let path: String
    let isDirectory: Bool
    /// The archive's own entry. `nil` for a folder only implied by its paths.
    let record: EntryRecord?
    var children: [ArchiveNode] = []

    /// A folder's figures cover everything beneath it.
    var size: UInt64?
    var packedSize: UInt64?
    /// Files beneath a folder, recursively; 1 for a file.
    var fileCount = 0

    /// `name` folded once at build (case and accents removed): searching is then a
    /// substring test, not a Foundation folding of both sides per node.
    let searchName: String
    /// Lowercased extension after the last dot, by `NSString.pathExtension`'s rule.
    let lowercasedFileExtension: String

    /// Descendants in the tree's depth-first `allNodes`, one contiguous range.
    var subtreeRange: Range<Int> = 0..<0
    /// Holding folder, weak (the tree owns nodes via `children`); root reads nil.
    weak var parent: ArchiveNode?

    init(id: Int, name: String, path: String, isDirectory: Bool, record: EntryRecord?) {
        self.id = id
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.record = record
        searchName = Self.foldedSearchString(name)
        lowercasedFileExtension = Self.lowercasedExtension(of: name)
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

    /// Table outline: `nil` makes a leaf, `[]` an empty folder.
    var outlineChildren: [ArchiveNode]? { isDirectory ? children : nil }

    /// The node and everything below it, depth first, iteratively.
    var subtree: [ArchiveNode] {
        var result: [ArchiveNode] = []
        if !subtreeRange.isEmpty { result.reserveCapacity(subtreeRange.count) }
        var stack: [ArchiveNode] = [self]
        while let node = stack.popLast() {
            result.append(node)
            for child in node.children.reversed() {
                stack.append(child)
            }
        }
        return result
    }

    // MARK: - Build-time folding
    /// Search folding for `searchName` and (once) the query. ASCII is plain
    /// lowercasing; other text takes Foundation folding, so `Résumé` finds `resume`.
    static func foldedSearchString(_ value: String) -> String {
        var hasUppercase = false
        for byte in value.utf8 {
            if byte >= 128 {
                return value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
            }
            if byte >= 65 && byte <= 90 { hasUppercase = true }
        }
        return hasUppercase ? value.lowercased() : value
    }

    /// `NSString.pathExtension` of one name, lowercased: after the last dot of the
    /// last component, unless that component is all dots before it (`.hidden`, `..txt`).
    static func lowercasedExtension(of name: String) -> String {
        let utf8 = name.utf8
        var index = utf8.endIndex
        var dot: String.Index?
        while index > utf8.startIndex {
            index = utf8.index(before: index)
            if utf8[index] == 46 {
                dot = index
                break
            }
            if utf8[index] == 47 { return "" }
        }
        guard let dot, dot > utf8.startIndex else { return "" }
        let start = utf8.index(after: dot)
        guard start < utf8.endIndex else { return "" }
        var prefix = dot
        while true {
            prefix = utf8.index(before: prefix)
            let byte = utf8[prefix]
            if byte != 46 && byte != 47 { break }
            if byte == 47 || prefix == utf8.startIndex { return "" }
        }
        return String(name[start..<utf8.endIndex]).lowercased()
    }

    // MARK: Sort keys — Table sorts via key paths to Comparable values; unknown first.
    var sortSize: UInt64 { size ?? 0 }
    var sortPackedSize: UInt64 { packedSize ?? 0 }
    var sortRatio: Double { ratio ?? -1 }
    var sortModified: Date { modified ?? .distantPast }
    var sortChecksum: UInt32 { checksum ?? 0 }
    var sortPermissions: UInt16 { posixPermissions ?? 0 }

}
