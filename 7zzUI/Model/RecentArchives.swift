//
//  RecentArchives.swift
//  7zzUI
//
//  The archives opened last, for File › Open Recent and the Dock menu.
//

import AppKit
import Foundation
import Observation

/// The sandbox bookmark calls, injectable so tests can hold them in flight.
nonisolated struct RecentBookmarkClient: Sendable {
    var create: @Sendable (URL) -> Data?
    var resolve: @Sendable (Data) -> URL?
    var startAccess: @Sendable (URL) -> Bool

    static let live = RecentBookmarkClient(
        create: { url in
            // Make the bookmark while the file's access is open.
            let started = url.startAccessingSecurityScopedResource()
            defer { if started { url.stopAccessingSecurityScopedResource() } }
            return try? url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil)
        },
        resolve: { bookmark in
            var isStale = false
            return try? URL(
                resolvingBookmarkData: bookmark,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale)
        },
        startAccess: { $0.startAccessingSecurityScopedResource() })
}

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
    nonisolated static let limit = 10

    private let defaults: UserDefaults
    private let bookmarks: RecentBookmarkClient
    private(set) var entries: [Entry]
    /// The record whose bookmark is still being made; a clear or a newer
    /// record for the same path makes its answer stale.
    @ObservationIgnored private var pendingBookmarks: [String: UUID] = [:]

    /// Injectable so a test writes to its own suite instead of the person's
    /// list of recently opened archives.
    init(
        defaults: UserDefaults = .standard,
        bookmarks: RecentBookmarkClient = .live
    ) {
        self.defaults = defaults
        self.bookmarks = bookmarks
        entries = Self.load(from: defaults)
    }

    /// Newest first, one entry per path. The entry appears at once; its
    /// bookmark is made off the main actor and fills in when it arrives.
    /// A file the sandbox will not bookmark is still worth listing.
    @discardableResult
    func record(_ url: URL) -> Task<Void, Never> { record([url]) }

    /// As if each were recorded in turn, the last one ending up newest, but
    /// saved once: files opened together arrive together.
    @discardableResult
    func record(_ urls: [URL]) -> Task<Void, Never> {
        let urls = urls.suffix(Self.limit)
        guard !urls.isEmpty else { return Task {} }
        let token = UUID()
        var updated = entries
        for url in urls {
            let path = url.standardizedFileURL.path(percentEncoded: false)
            // A failed bookmark must not replace one that still works, or the
            // entry would stop opening when its permission is needed.
            let existing = updated.first { $0.path == path }?.bookmark
            updated.removeAll { $0.path == path }
            updated.insert(Entry(id: path, path: path, bookmark: existing), at: 0)
            pendingBookmarks[path] = token
            // The system's own list, so the Dock and other apps show it too.
            if defaults === UserDefaults.standard {
                NSDocumentController.shared.noteNewRecentDocumentURL(url)
            }
        }
        entries = Array(updated.prefix(Self.limit))
        persist()
        let bookmarks = self.bookmarks
        return Task { [weak self] in
            let made = await Task.detached(priority: .utility) {
                urls.map { ($0.standardizedFileURL.path(percentEncoded: false), bookmarks.create($0)) }
            }.value
            self?.fillIn(made, token: token)
        }
    }

    private func fillIn(_ made: [(path: String, bookmark: Data?)], token: UUID) {
        var updated = entries
        for (path, bookmark) in made where pendingBookmarks[path] == token {
            pendingBookmarks[path] = nil
            guard let bookmark, let index = updated.firstIndex(where: { $0.path == path }) else { continue }
            updated[index] = Entry(id: updated[index].id, path: path, bookmark: bookmark)
        }
        guard updated != entries else { return }
        entries = updated
        persist()
    }

    /// Opens an entry the way the Finder would: bookmark first, since the
    /// archive may have moved since it was listed. Resolving the bookmark
    /// and starting its security scope happen off the main actor.
    func open(_ entry: Entry, using model: AppModel) {
        let bookmarks = self.bookmarks
        Task { @MainActor in
            let url = await Task.detached(priority: .userInitiated) {
                entry.bookmark.flatMap(bookmarks.resolve) ?? URL(filePath: entry.path)
            }.value
            // Held for the app's lifetime, as a granted folder's scope is: the
            // browse or extraction this starts outlives this call.
            _ = await Task.detached(priority: .userInitiated) {
                bookmarks.startAccess(url)
            }.value
            await model.open([url])
        }
    }

    func clear() {
        entries = []
        pendingBookmarks.removeAll()
        persist()
        if defaults === UserDefaults.standard {
            NSDocumentController.shared.clearRecentDocuments(nil)
        }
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
