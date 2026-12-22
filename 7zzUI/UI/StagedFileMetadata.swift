//
//  StagedFileMetadata.swift
//  7zzUI
//
//  What the Finder reports about a gathered file, read once.
//

import AppKit
import QuickLook
import SevenZipCore
import SwiftUI

/// Nonisolated so `MetadataCache` can build it off the main actor while
/// prewarming; the icon and resource values it reads are safe to fetch there.
nonisolated struct StagedFileMetadata {
    /// Nil for a folder: the Finder shows no size until asked to work it out.
    let bytes: Int64?
    let kind: String
    let icon: NSImage

    var size: String { bytes.map { Display.bytes(UInt64($0)) } ?? "--" }

    init(url: URL) {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .localizedTypeDescriptionKey])
        if values?.isDirectory != true, let bytes = values?.fileSize {
            self.bytes = Int64(bytes)
        } else {
            bytes = nil
        }
        kind = values?.localizedTypeDescription ?? ""
        icon = NSWorkspace.shared.icon(forFile: url.path(percentEncoded: false))
    }
}
