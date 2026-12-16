//
//  RecentArchives.swift
//  7zzUI
//
//  The archives opened last, for File › Open Recent and the Dock menu.
//

import AppKit
import Foundation
import Observation

@MainActor @Observable
final class RecentArchives {
    struct Entry: Codable, Identifiable, Equatable, Sendable {
        let id: String
        let path: String
        let bookmark: Data?

        /// The archive's own name: a menu of full paths is unreadable.
        var name: String {
            URL(filePath: path).lastPathComponent
        }
    }

    static let shared = RecentArchives()

    private static let key = "RecentArchives"
    private static let limit = 10

    private let defaults: UserDefaults
    private(set) var entries: [Entry]

    /// Injectable so a test writes to its own suite instead of the person's
    /// list of recently opened archives.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        entries = Self.load(from: defaults)
    }

    /// Newest first, one entry per path. The bookmark is made best-effort:
    /// a file the sandbox will not bookmark is still worth listing.
    func record(_ url: URL) {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        let bookmark = try? url.bookmarkData(
            options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        // A failed bookmark must not replace one that still works, or the
        // entry would stop opening when its permission is needed.
        let existing = entries.first { $0.path == path }?.bookmark
        entries.removeAll { $0.path == path }
        entries.insert(Entry(id: path, path: path, bookmark: bookmark ?? existing), at: 0)
        if entries.count > Self.limit {
            entries.removeLast(entries.count - Self.limit)
        }
        persist()
        // The system's own list, so the Dock and other apps show it too.
        if defaults === UserDefaults.standard {
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
        }
    }

    /// Opens an entry the way the Finder would: bookmark first, since the
    /// archive may have moved since it was listed.
    func open(_ entry: Entry, using model: AppModel) {
        let url = resolvedURL(for: entry) ?? URL(filePath: entry.path)
        // Held for the app's lifetime, as a granted folder's scope is: the
        // browse or extraction this starts outlives this call.
        _ = url.startAccessingSecurityScopedResource()
        Task { @MainActor in await model.open([url]) }
    }

    func clear() {
        entries = []
        persist()
        if defaults === UserDefaults.standard {
            NSDocumentController.shared.clearRecentDocuments(nil)
        }
    }

    private func resolvedURL(for entry: Entry) -> URL? {
        guard let bookmark = entry.bookmark else { return nil }
        var isStale = false
        return try? URL(
            resolvingBookmarkData: bookmark,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale)
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(entries), forKey: Self.key)
    }

    private static func load(from defaults: UserDefaults) -> [Entry] {
        guard let data = defaults.data(forKey: key),
            let stored = try? JSONDecoder().decode([Entry].self, from: data)
        else { return [] }
        return Array(stored.prefix(limit))
    }
}
