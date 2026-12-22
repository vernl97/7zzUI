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
    private let defaults: UserDefaults
    private let operations: FolderAccessOperations
    private let log = Logger(subsystem: "com.lahloh.7zzUI", category: "sandbox")

    /// path → bookmark, as persisted.
    private var bookmarks: [String: Data]
    /// Folders whose security scope this process has opened, keyed by path.
    /// Held while the grant exists (one start per folder, never repeated), and
    /// stopped by `forget`/`forgetEverything` so that revoking a grant really
    /// ends access instead of leaving it live until relaunch.
    private var opened: [String: URL] = [:]
    /// Opened folders that are here to stay: granted this session, or found to
    /// give access to something. Any other scope is released after its check.
    private var kept: Set<String> = []
    /// Checks relying on a folder's scope right now, so that one check giving
    /// up does not close it under another.
    private var users: [String: Int] = [:]
    /// Bookmarks being resolved, so two checks at once start a scope only once.
    private var opening: [String: (bookmark: Data, task: Task<Void, Never>)] = [:]
    /// Counted so a grant still being recorded notices it was forgotten.
    private var forgetCounts: [String: Int] = [:]
    private var forgetEverythingCount = 0

    init(
        defaults: UserDefaults = .standard,
        operations: FolderAccessOperations = .live
    ) {
        self.defaults = defaults
        self.operations = operations
        let raw = defaults.dictionary(forKey: defaultsKey) as? [String: Data] ?? [:]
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
    /// stored bookmark for it or for a folder above it. Only the slow sandbox
    /// work leaves the main actor; the dictionaries stay here.
    @discardableResult
    func prepare(_ folder: URL) async -> Bool {
        let path = Self.key(for: folder)
        if await probe(path) { return true }

        for candidate in Self.selfAndAncestors(of: folder) {
            guard let bookmark = bookmarks[candidate] else { continue }
            users[candidate, default: 0] += 1
            // Started once per folder: starting again would add an unbalanced
            // reference that forget() could not release.
            if opened[candidate] == nil { await open(candidate, with: bookmark) }
            let isWritable = opened[candidate] == nil ? false : await probe(path)
            users[candidate, default: 1] -= 1
            // Asked again: it may have been forgotten during the check.
            if isWritable, opened[candidate] != nil {
                kept.insert(candidate)
                return true
            }
            releaseIfUnused(candidate)
        }
        return false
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
    func grant(_ folder: URL) async -> Bool {
        let path = Self.key(for: folder)
        let forgets = forgetCount(of: path)
        let operations = self.operations
        let granted: (bookmark: Data?, started: Bool)? = await Task.detached(priority: .userInitiated) {
            guard operations.probe(path) else { return nil }
            return (operations.makeBookmark(folder), operations.start(folder))
        }.value
        guard let granted else {
            log.error("not granting folder that is not writable \(path, privacy: .public)")
            return false
        }
        guard forgetCount(of: path) == forgets else {
            if granted.started { stopInBackground(folder) }
            return false
        }
        if let bookmark = granted.bookmark {
            bookmarks[path] = bookmark
            persist()
        } else {
            // Not fatal: access lasts for this launch either way.
            log.error("could not bookmark \(path, privacy: .public)")
        }
        // The new scope is already open, so access never lapses in between.
        let previous = opened[path]
        opened[path] = granted.started ? folder : nil
        if granted.started { kept.insert(path) } else { kept.remove(path) }
        if let previous { stopInBackground(previous) }
        return true
    }

    /// The folders granted so far, as the person chose them.
    var grantedFolders: [URL] {
        bookmarks.keys.sorted().map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    /// Whether a granted folder still opens: it exists, its bookmark
    /// resolves, and the sandbox lets us write there.
    func isReachable(_ folder: URL) async -> Bool {
        await prepare(folder)
    }

    func forget(_ folder: URL) {
        let path = Self.key(for: folder)
        forgetCounts[path, default: 0] += 1
        bookmarks[path] = nil
        kept.remove(path)
        persist()
        if let url = opened.removeValue(forKey: path) { stopInBackground(url) }
    }

    func forgetEverything() {
        forgetEverythingCount += 1
        bookmarks.removeAll()
        kept.removeAll()
        let urls = Array(opened.values)
        opened.removeAll()
        defaults.removeObject(forKey: defaultsKey)
        for url in urls { stopInBackground(url) }
    }

    private func forgetCount(of path: String) -> Int {
        forgetCounts[path, default: 0] + forgetEverythingCount
    }

    // MARK: - Opening

    private func open(_ candidate: String, with bookmark: Data) async {
        if let current = opening[candidate], current.bookmark == bookmark {
            return await current.task.value
        }
        let task = Task { await resolveAndOpen(candidate, with: bookmark) }
        opening[candidate] = (bookmark, task)
        await task.value
        if opening[candidate]?.task == task { opening[candidate] = nil }
    }

    /// Every step off the main actor is followed by the same question: is this
    /// still the bookmark we hold? Forgetting removes it and granting replaces
    /// it, and either one wins over an answer that arrives late.
    private func resolveAndOpen(_ candidate: String, with bookmark: Data) async {
        let operations = self.operations
        let resolved = await Task.detached(priority: .userInitiated) {
            operations.resolve(bookmark)
        }.value
        guard let resolved else {
            // Keep the bookmark. A folder on an unmounted external or network
            // volume fails to resolve too, and deleting it here (reachable
            // from merely opening the Permissions list) cost people their
            // grant until they re-picked the folder. Only forget(_:) removes.
            log.error("could not resolve bookmark for \(candidate, privacy: .public)")
            return
        }
        guard bookmarks[candidate] == bookmark else { return }
        let url = resolved.url
        let started = await Task.detached(priority: .userInitiated) { operations.start(url) }.value
        guard started else { return }
        guard bookmarks[candidate] == bookmark, opened[candidate] == nil else {
            stopInBackground(url)
            return
        }
        opened[candidate] = url
        // Refresh only once the scope is open: a stale bookmark made
        // from a URL we have no access to can fail or lose the scope.
        guard resolved.stale else { return }
        let refreshed = await Task.detached(priority: .utility) { operations.makeBookmark(url) }.value
        guard let refreshed, bookmarks[candidate] == bookmark else { return }
        bookmarks[candidate] = refreshed
        persist()
    }

    /// An ancestor that did not help: don't hold its scope for nothing.
    private func releaseIfUnused(_ candidate: String) {
        guard users[candidate, default: 0] == 0, !kept.contains(candidate),
            let url = opened.removeValue(forKey: candidate)
        else { return }
        stopInBackground(url)
    }

    private func probe(_ path: String) async -> Bool {
        let probe = operations.probe
        return await Task.detached(priority: .userInitiated) { probe(path) }.value
    }

    private func stopInBackground(_ url: URL) {
        let stop = operations.stop
        Task.detached(priority: .utility) { stop(url) }
    }

    private func persist() {
        defaults.set(bookmarks, forKey: defaultsKey)
    }

    // MARK: -

    nonisolated static func probeWritable(_ path: String) -> Bool {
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
}
