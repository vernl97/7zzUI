//
//  EntryFilter.swift
//  7zzUI
//
//  Narrowing the browser to one kind of file.
//

import Foundation
import SevenZipKit
import UniformTypeIdentifiers
import os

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
        return extensionAdmits(node.lowercasedFileExtension)
    }

    /// `admits` with the per-extension verdict memoised by the caller: a search
    /// pass tests thousands of nodes sharing a handful of extensions, so one
    /// dictionary hit per node replaces a lock acquisition per node.
    func admits(_ node: ArchiveNode, extensionVerdicts: inout [String: Bool]) -> Bool {
        guard !node.isDirectory else { return false }
        if self == .everything { return true }
        if self == .encrypted { return node.isEncrypted }
        guard !node.isSymbolicLink else { return false }
        let ext = node.lowercasedFileExtension
        if let verdict = extensionVerdicts[ext] { return verdict }
        let verdict = extensionAdmits(ext)
        extensionVerdicts[ext] = verdict
        return verdict
    }

    private func extensionAdmits(_ ext: String) -> Bool {
        if self == .archives { return ArchiveNaming.droppedArchiveExtensions.contains(ext) }
        guard !ext.isEmpty else { return false }
        let kind = Self.kind(forExtension: ext)
        switch self {
        case .images: return kind.isImage
        case .movies: return kind.isMovie
        case .audio: return kind.isAudio
        case .sourceCode: return kind.isSourceCode
        case .documents: return kind.isDocument
        case .everything, .encrypted, .archives:
            return true
        }
    }

    /// What an extension's UTType conforms to, resolved once per extension:
    /// a search tests thousands of nodes against a handful of extensions,
    /// and `UTType(filenameExtension:)` plus conformance walks per node was
    /// the search's real cost. The lock is unfair and uncontended — a
    /// lookup and, on first sight of an extension, an insert.
    private static func kind(forExtension ext: String) -> ExtensionKind {
        if let cached = extensionKinds.withLock({ $0[ext] }) {
            return cached
        }
        let kind = ExtensionKind(utType: UTType(filenameExtension: ext))
        extensionKinds.withLock { $0[ext] = kind }
        return kind
    }

    private static let extensionKinds = OSAllocatedUnfairLock<[String: ExtensionKind]>(uncheckedState: [:])

    /// The filter-relevant conformances of one extension's type. An unknown
    /// extension has none, which is also the cached answer for it.
    private struct ExtensionKind: Sendable {
        var isImage = false
        var isMovie = false
        var isAudio = false
        var isSourceCode = false
        var isDocument = false

        init(utType type: UTType?) {
            guard let type else { return }
            isImage = type.conforms(to: .image)
            isMovie = type.conforms(to: .movie)
            isAudio = type.conforms(to: .audio)
            isSourceCode = type.conforms(to: .sourceCode) || type.conforms(to: .script)
            isDocument =
                type.conforms(to: .text) && !type.conforms(to: .sourceCode)
                || type.conforms(to: .pdf)
                || type.conforms(to: .presentation)
                || type.conforms(to: .spreadsheet)
                || type.conforms(to: .rtf)
        }
    }
}
