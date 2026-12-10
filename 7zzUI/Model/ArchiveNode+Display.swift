//
//  ArchiveNode+Display.swift
//  7zzUI
//
//  How a node describes itself for display.
//

import Foundation
import SevenZipKit
import UniformTypeIdentifiers

// MARK: - Display

nonisolated extension ArchiveNode {
    /// `rwxr-xr-x`, prefixed `d` or `l` like `ls -l`.
    var permissionsDescription: String {
        guard let mode = posixPermissions else { return "" }
        let kind = isDirectory ? "d" : (isSymbolicLink ? "l" : "-")
        let symbols: [(UInt16, Character)] = [
            (0o400, "r"), (0o200, "w"), (0o100, "x"),
            (0o040, "r"), (0o020, "w"), (0o010, "x"),
            (0o004, "r"), (0o002, "w"), (0o001, "x"),
        ]
        return kind + String(symbols.map { mode & $0.0 != 0 ? $0.1 : "-" })
    }

    /// CRC32 as 7-Zip prints it: eight uppercase hex digits.
    var checksumDescription: String {
        guard let checksum else { return "" }
        return String(format: "%08X", checksum)
    }

    var ratioDescription: String {
        guard let ratio else { return "" }
        return ratio.formatted(.percent.precision(.fractionLength(0)))
    }

    var kindDescription: String {
        if isDirectory {
            return UTType.folder.localizedDescription ?? String(localized: "Folder")
        }
        if isSymbolicLink {
            return UTType.symbolicLink.localizedDescription ?? String(localized: "Alias")
        }
        let ext = (name as NSString).pathExtension
        if !ext.isEmpty, let type = UTType(filenameExtension: ext), let desc = type.localizedDescription {
            return desc
        }
        return String(localized: "Document")
    }
}
