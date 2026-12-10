//
//  EntryFilter.swift
//  7zzUI
//
//  Narrowing the browser to one kind of file.
//

import Foundation
import SevenZipKit
import UniformTypeIdentifiers

/// Narrows the browser to one kind of file.
nonisolated enum EntryFilter: String, CaseIterable, Identifiable, Sendable {
    case everything
    case images
    case movies
    case audio
    case documents
    case sourceCode
    case archives
    case encrypted

    var id: String { rawValue }

    var title: String {
        switch self {
        case .everything: String(localized: "Everything")
        case .images: String(localized: "Images")
        case .movies: String(localized: "Movies")
        case .audio: String(localized: "Audio")
        case .documents: String(localized: "Documents")
        case .sourceCode: String(localized: "Source Code")
        case .archives: String(localized: "Archives")
        case .encrypted: String(localized: "Encrypted")
        }
    }

    var systemImage: String {
        switch self {
        case .everything: "line.3.horizontal.decrease"
        case .images: "photo"
        case .movies: "film"
        case .audio: "waveform"
        case .documents: "doc.text"
        case .sourceCode: "chevron.left.forwardslash.chevron.right"
        case .archives: "archivebox"
        case .encrypted: "lock"
        }
    }

    /// Whether a file node belongs. Folders never do: a filtered view is a
    /// flat list of matching files, since a folder "being an image" means
    /// nothing. Nor does a symlink to a kind: what it holds is a path.
    func admits(_ node: ArchiveNode) -> Bool {
        guard !node.isDirectory else { return false }
        if self == .everything { return true }
        if self == .encrypted { return node.isEncrypted }
        guard !node.isSymbolicLink else { return false }

        let ext = (node.name as NSString).pathExtension
        if self == .archives {
            return ArchiveNaming.droppedArchiveExtensions.contains(ext.lowercased())
        }
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return false }
        switch self {
        case .images: return type.conforms(to: .image)
        case .movies: return type.conforms(to: .movie)
        case .audio: return type.conforms(to: .audio)
        case .sourceCode: return type.conforms(to: .sourceCode) || type.conforms(to: .script)
        case .documents:
            return type.conforms(to: .text) && !type.conforms(to: .sourceCode)
                || type.conforms(to: .pdf)
                || type.conforms(to: .presentation)
                || type.conforms(to: .spreadsheet)
                || type.conforms(to: .rtf)
        case .everything, .encrypted, .archives:
            return true
        }
    }
}
