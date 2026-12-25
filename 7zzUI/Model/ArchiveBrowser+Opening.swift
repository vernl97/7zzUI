//
//  ArchiveBrowser+Opening.swift
//  7zzUI
//
//  Opening the archive the window was opened on, and the innermost
//  archive it wraps.
//

import AppKit
import Foundation
import Observation
import SevenZipCore
import SevenZipKit

extension ArchiveBrowser {
    // MARK: - Opening

    /// Opens the archive, asking for a password if its entry list is
    /// encrypted, and goes straight through a compressor to the archive
    /// inside it.
    func open() async {
        phase = .opening
        do {
            try await withSecurityScopedAccess(to: [url]) { await openWithAccess() }
        } catch {
            phase = .failed(error.archiveDescription)
        }
    }

    private func openWithAccess() async {
        let url = url
        archiveQuarantine = await Task.detached(priority: .userInitiated) {
            Quarantine.properties(of: url)
        }.value

        var password = preferences.offersKeychain ? await PasswordStore.load(for: url) : nil
        loadedKeychainPassword = password
        var incorrect = password != nil
        var remember = false
        while true {
            do {
                let archive = try await Archive.open(url, password: provider(password))
                if remember, let password {
                    await PasswordStore.store(password, for: url)
                    loadedKeychainPassword = password
                } else if archive.hasEncryptedHeader {
                    await dropSavedPassword(disprovedBy: password)
                }
                // Kept for encrypted entries too, not just an encrypted
                // header: otherwise a remembered zip password was read and
                // dropped, and every extract or preview asked again. Not
                // kept when nothing is encrypted, or an add would encrypt
                // new entries with a stale one.
                let needsPassword =
                    archive.hasEncryptedHeader || archive.hasEncryptedEntries
                let level = await makeLevel(
                    archive, title: url.lastPathComponent,
                    password: needsPassword ? password : nil,
                    isInPlace: false)
                withoutHistory { levels = [level] }
                // The order or the search may have changed while it opened.
                resort()
                phase = .ready
                if editor == nil { editor = ArchiveEditor(url: url, scratch: scratch, limits: editorLimits) }
                break
            } catch  where error.isPasswordProblem {
                guard
                    let answer = await askPassword(
                        for: url.lastPathComponent, incorrect: incorrect,
                        offersKeychain: preferences.offersKeychain)
                else {
                    phase = .failed(String(localized: "This archive is encrypted."))
                    return
                }
                password = answer.password
                remember = answer.remember
                incorrect = true
            } catch {
                phase = .failed(error.archiveDescription)
                return
            }
        }

        if let wrapped = Self.wrappedArchive(in: levels[0].archive),
            let node = levels[0].tree.allNodes.first(where: { $0.record?.index == wrapped })
        {
            await descend(into: node)
            // Going straight through the compressor is not a step to undo.
            backHistory = []
            forwardHistory = []
        }
    }

    /// For a compressor holding a single archive — the tar in a `.tar.gz` —
    /// the index of that archive. Nothing else is worth skipping past: a zip
    /// that happens to contain one zip is still a zip you may want to see.
    nonisolated static func wrappedArchive(in archive: Archive) -> Int? {
        guard compressorFormats.contains(archive.formatName),
            archive.entries.count == 1,
            let only = archive.entries.first,
            !only.isDirectory,
            ArchiveNaming.droppedArchiveExtensions.contains(
                (only.path as NSString).pathExtension.lowercased())
        else { return nil }
        return Int(only.index)
    }

    /// Formats that wrap one stream, as the engine names them.
    nonisolated static let compressorFormats: Set<String> = [
        "gzip", "bzip2", "xz", "zstd", "lzma", "lzma86", "Z",
    ]

    func makeLevel(
        _ archive: Archive, title: String, password: String?,
        isInPlace: Bool
    ) async -> Level {
        let comparators = sortOrder
        let tree = await Task.detached(priority: .userInitiated) {
            var tree = ArchiveTree(entries: archive.entries)
            tree.sort(using: comparators)
            return tree
        }.value
        return Level(
            archive: archive, tree: tree, title: title, password: password,
            isInPlace: isInPlace)
    }
}
