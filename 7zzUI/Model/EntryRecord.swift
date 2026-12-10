//
//  EntryRecord.swift
//  7zzUI
//
//  One archive entry as a plain value, detached from the engine.
//

import Foundation
import SevenZipKit
import UniformTypeIdentifiers

/// The part of an `SZKArchiveEntry` the tree needs, as a value.
///
/// A plain struct so the tree can be built off the main actor, and so tests
/// can describe an archive without having to write one.
nonisolated struct EntryRecord: Sendable {
    var index: Int
    var path: String
    var isDirectory = false
    var isSymbolicLink = false
    var isEncrypted = false
    var size: UInt64?
    var packedSize: UInt64?
    var checksum: UInt32?
    var modified: Date?
    var posixPermissions: UInt16?
    var method = ""

    init(
        index: Int, path: String, isDirectory: Bool = false, isSymbolicLink: Bool = false,
        isEncrypted: Bool = false, size: UInt64? = nil, packedSize: UInt64? = nil,
        checksum: UInt32? = nil, modified: Date? = nil, posixPermissions: UInt16? = nil,
        method: String = ""
    ) {
        self.index = index
        self.path = path
        self.isDirectory = isDirectory
        self.isSymbolicLink = isSymbolicLink
        self.isEncrypted = isEncrypted
        self.size = size
        self.packedSize = packedSize
        self.checksum = checksum
        self.modified = modified
        self.posixPermissions = posixPermissions
        self.method = method
    }

    init(_ entry: SZKArchiveEntry) {
        index = Int(entry.index)
        path = entry.path
        isDirectory = entry.isDirectory
        isSymbolicLink = entry.isSymbolicLink
        isEncrypted = entry.isEncrypted
        size = entry.uncompressedSize?.uint64Value
        packedSize = entry.compressedSize?.uint64Value
        checksum = entry.checksum?.uint32Value
        modified = entry.modificationDate
        posixPermissions = entry.posixPermissions?.uint16Value
        method = entry.method
    }
}
