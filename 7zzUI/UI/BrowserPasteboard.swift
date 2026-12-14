//
//  BrowserPasteboard.swift
//  7zzUI
//
//  ⌘C in the browser: the Finder gets file promises, not files, so entries
//  are unpacked only when — and where — they are pasted.
//

import AppKit

@MainActor
enum BrowserPasteboard {
    /// The delegate the providers still name. `NSFilePromiseProvider` holds
    /// its delegate weakly, and the Finder may not ask for the files until
    /// the paste, so one copy's delegate stays alive until the next copy.
    // periphery:ignore - retention only; the providers hold it weakly
    private static var delegate: ArchivePromiseDelegate?

    /// Puts `ids` on the general pasteboard as file promises.
    static func copy(_ ids: Set<ArchiveNode.ID>, from browser: ArchiveBrowser) {
        guard let level = browser.current else { return }
        var nodes = ids.compactMap { level.tree.node($0) }
        guard !nodes.isEmpty else { return }
        // A folder brings what is inside it; its contents need no promises.
        let folders = nodes.filter(\.isDirectory).map { $0.path + "/" }
        nodes.removeAll { node in folders.contains { node.path.hasPrefix($0) } }
        guard !nodes.isEmpty else { return }
        nodes.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }

        let delegate = ArchivePromiseDelegate()
        delegate.browser = browser
        self.delegate = delegate
        let providers = nodes.map {
            ArchivePromiseDelegate.provider(for: $0, from: level.id, delegate: delegate)
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(providers)
    }
}
