//
//  ArchiveBrowser+Extracting.swift
//  7zzUI
//
//  Extracting the selection, or everything, to a folder the person
//  picks.
//

import AppKit
import Foundation
import Observation
import SevenZipCore
import SevenZipKit

extension ArchiveBrowser {
    // MARK: - Extracting

    /// Files and bytes the selection covers. The toolbar, status bar and
    /// Inspector all show it, so the tree is walked once per change, by
    /// whichever asks first: a level change sets the levels and then clears
    /// the selection, and nothing is worked out for the state in between.
    var selectionSummary: (files: Int, bytes: UInt64) {
        guard !selection.isEmpty, let level = current else { return (0, 0) }
        if let cachedSelectionSummary { return cachedSelectionSummary }
        let summary = level.tree.summary(of: selection)
        cachedSelectionSummary = summary
        return summary
    }

    /// What "Extract" would take: the selection, or everything.
    var extractionSummary: String {
        guard let level = current else { return "" }
        if selection.isEmpty {
            return String(localized: "Everything in “\(level.title)”")
        }
        let (files, bytes) = selectionSummary
        return "\(Display.count(UInt64(files), .file)), \(Display.bytes(bytes))"
    }

    /// Queues the selection — or the whole archive when nothing is selected
    /// — for extraction into `folder`.
    ///
    /// A selection lands without the folders its entries share, the way a
    /// file dragged out of a Finder window leaves its parents behind. The
    /// whole archive gets the same treatment as a drop: its own folder unless
    /// it has a single root.
    func extract(to folder: URL) async {
        guard let level = current else { return }
        var password = level.password
        let indexes = selection.isEmpty ? nil : level.tree.entryIndexes(for: selection)
        if let indexes, indexes.isEmpty { return }

        // Ask now, while the window that needs the answer is in front, rather
        // than from the queue later.
        let encrypted = level.archive.entries.contains { entry in
            entry.isEncrypted && (indexes?.contains(Int(entry.index)) ?? true)
        }
        if encrypted, password == nil {
            guard let answer = await askPassword(for: level.title, incorrect: false) else { return }
            password = answer.password
        }

        let title: String
        if indexes == nil {
            title = level.title
        } else if selection.count == 1, let id = selection.first, let node = level.tree.node(id) {
            title = String(localized: "\(node.name) from \(level.title)")
        } else {
            title = String(localized: "\(Display.count(UInt64(selection.count), .item)) from \(level.title)")
        }
        queue.enqueue([
            .extractEntries(
                EntrySelection(
                    archive: level.archive,
                    archiveName: level.title,
                    indexes: indexes,
                    destination: folder,
                    password: password,
                    title: title,
                    keychainURL: levels.count == 1 ? url : nil,
                    archiveFolder: defaultDestination,
                    archiveQuarantine: archiveQuarantine))
        ])
    }

    /// The folder the root archive sits in: the natural default for both the
    /// panel and "Extract Here".
    var defaultDestination: URL { url.deletingLastPathComponent() }
}
