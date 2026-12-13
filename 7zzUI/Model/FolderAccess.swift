//
//  FolderAccess.swift
//  7zzUI
//
//  Write access to folders, under App Sandbox.
//
//  Dropping a file on a sandboxed app grants access to *that file*, not to the
//  folder around it — so "extract next to the archive" is not something the
//  app can simply do. It has to be granted, once, through an open panel, and
//  then remembered as an app-scoped bookmark.
//
//  This is why the destination flow asks instead of failing: the first
//  extraction into a folder costs one panel, and none after that.
//

import Foundation
import OSLog

@MainActor
final class FolderAccess {
    static let shared = FolderAccess()

    private let defaultsKey = "GrantedFolderBookmarks"
    private let log = Logger(subsystem: "com.lahloh.7zzUI", category: "sandbox")

    /// path → bookmark, as persisted.
    private var bookmarks: [String: Data]
    /// Folders whose security scope this process has opened, keyed by path.
    /// Held while the grant exists (one start per folder, never repeated), and
    /// stopped by `forget`/`forgetEverything` so that revoking a grant really
    /// ends access instead of leaving it live until relaunch.
    private var opened: [String: URL] = [:]

    private init() {
        let raw = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Data] ?? [:]
        var normalized: [String: Data] = [:]
        for (path, data) in raw {
            normalized[Self.key(for: path)] = data
        }
        bookmarks = normalized
    }

    /// Makes `folder` writable if we can, and says whether it worked.
    ///
    /// Tries, in order: the folder as it stands (a folder the user picked this
    /// session, or one outside the sandbox's reach in the first place), then a
    /// stored bookmark for it or for a folder above it.
    @discardableResult
    func prepare(_ folder: URL) -> Bool {
        let path = Self.key(for: folder)
        if isWritable(path) { return true }

        for candidate in Self.selfAndAncestors(of: folder) {
            guard let bookmark = bookmarks[candidate] else { continue }
            if opened[candidate] != nil {
                // Already started once; starting again would add an
                // unbalanced reference that forget() could not release.
                if isWritable(path) { return true }
                continue
            }
            guard let (resolved, stale) = resolve(bookmark, for: candidate) else { continue }
            guard resolved.startAccessingSecurityScopedResource() else { continue }
            opened[candidate] = resolved
            // Refresh only once the scope is open: a stale bookmark made
            // from a URL we have no access to can fail or lose the scope.
            if stale { refresh(resolved, for: candidate) }
            if isWritable(path) { return true }
            // This ancestor did not help; don't hold its scope for nothing.
            resolved.stopAccessingSecurityScopedResource()
            opened[candidate] = nil
        }
        return false
    }

    /// `prepare` for callers on a hot path (a sheet's body, say): the plain
    /// filesystem check runs off the main actor, and only a folder that
    /// fails it falls through to the bookmark lookup.
    func prepareOffMain(_ folder: URL) async -> Bool {
        let path = Self.key(for: folder)
        if await Task.detached(operation: { Self.probeWritable(path) }).value { return true }
        return prepare(folder)
    }

    /// Whether `folder` could usefully be granted: it exists, is a
    /// directory, and the sandbox lets us write to it. A grant for a folder
    /// we cannot write to (the root, a read-only volume) would be inert —
    /// `prepare` stops before `/`, so it would never even be consulted —
    /// and remembering it only hides the problem until a job fails.
    nonisolated static func isGrantable(_ folder: URL) -> Bool {
        Self.probeWritable(Self.key(for: folder))
    }

    /// Records a folder the user just handed us through a panel, so the next
    /// job into it does not ask again.
    ///
    /// Returns whether the folder was granted. A folder that is not writable
    /// is not bookmarked, persisted, or scoped, so the caller can tell the
    /// user to pick another one instead of failing mid-job.
    @discardableResult
    func grant(_ folder: URL) -> Bool {
        let path = Self.key(for: folder)
        guard Self.isGrantable(folder) else {
            log.error("not granting folder that is not writable \(path, privacy: .public)")
            return false
        }
        do {
            let bookmark = try folder.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil)
            bookmarks[path] = bookmark
            UserDefaults.standard.set(bookmarks, forKey: defaultsKey)
        } catch {
            // Not fatal: access lasts for this launch either way.
            log.error("could not bookmark \(path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        if let previous = opened[path] {
            previous.stopAccessingSecurityScopedResource()
            opened[path] = nil
        }
        if folder.startAccessingSecurityScopedResource() {
            opened[path] = folder
        }
        return true
    }

    /// The folders granted so far, as the person chose them.
    var grantedFolders: [URL] {
        bookmarks.keys.sorted().map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    /// Whether a granted folder still opens: it exists, its bookmark
    /// resolves, and the sandbox lets us write there.
    func isReachable(_ folder: URL) -> Bool {
        prepare(folder)
    }

    func forget(_ folder: URL) {
        let path = Self.key(for: folder)
        bookmarks[path] = nil
        UserDefaults.standard.set(bookmarks, forKey: defaultsKey)
        if let url = opened.removeValue(forKey: path) {
            url.stopAccessingSecurityScopedResource()
        }
    }

    func forgetEverything() {
        bookmarks.removeAll()
        opened.values.forEach { $0.stopAccessingSecurityScopedResource() }
        opened.removeAll()
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }

    // MARK: -

    private func isWritable(_ path: String) -> Bool { Self.probeWritable(path) }

    private nonisolated static func probeWritable(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else { return false }
        // access(2) goes through the sandbox, so this answers the real question.
        return FileManager.default.isWritableFile(atPath: path)
    }

    private nonisolated static func key(for path: String) -> String {
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    private nonisolated static func key(for folder: URL) -> String {
        key(for: folder.standardized.path(percentEncoded: false))
    }

    nonisolated static func selfAndAncestors(of folder: URL) -> [String] {
        var result: [String] = []
        var current = folder.standardized
        while current.pathComponents.count > 1 {
            result.append(Self.key(for: current))
            current = current.deletingLastPathComponent()
        }
        return result
    }

    private func resolve(_ bookmark: Data, for path: String) -> (url: URL, stale: Bool)? {
        var stale = false
        guard
            let url = try? URL(
                resolvingBookmarkData: bookmark,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &stale)
        else {
            // Keep the bookmark. A folder on an unmounted external or network
            // volume fails to resolve too, and deleting it here (reachable
            // from merely opening the Permissions list) cost people their
            // grant until they re-picked the folder. Only forget(_:) removes.
            log.error("could not resolve bookmark for \(path, privacy: .public)")
            return nil
        }
        return (url, stale)
    }

    private func refresh(_ url: URL, for path: String) {
        if let refreshed = try? url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil)
        {
            bookmarks[path] = refreshed
            UserDefaults.standard.set(bookmarks, forKey: defaultsKey)
        }
    }
}
