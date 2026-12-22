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
    /// Which target folders a candidate scope was successfully prepared for.
    private var claimedBy: [String: Set<String>] = [:]
    /// Bumped on forget/grant so a resolve already in flight cannot come back.
    private var generation: UInt64 = 0
    private var inFlightPrepares: [String: (id: UUID, task: Task<Bool, Never>)] = [:]
    private var inFlightCandidates: [String: (id: UUID, epoch: UInt64, task: Task<CandidateOutcome, Never>)] = [:]

    private enum CandidateOutcome: Sendable {
        case unavailable
        case cancelled
        case opened(URL)
    }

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
        if let flight = inFlightPrepares[path] {
            return await flight.task.value
        }
        let id = UUID()
        let task = Task { @MainActor in
            await self.performPrepare(folder)
        }
        inFlightPrepares[path] = (id, task)
        let result = await task.value
        if inFlightPrepares[path]?.id == id { inFlightPrepares[path] = nil }
        return result
    }

    /// `prepare` for callers on a hot path (a sheet's body, say): the plain
    /// filesystem check runs off the main actor, and only a folder that
    /// fails it falls through to the bookmark lookup.
    func prepareOffMain(_ folder: URL) async -> Bool {
        await prepare(folder)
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
        generation &+= 1
        let captured = generation
        let operations = self.operations
        let result: (grantable: Bool, bookmark: Data?, started: Bool) = await Task.detached(
            priority: .userInitiated
        ) {
            guard operations.probe(path) else { return (false, nil, false) }
            let bookmark = operations.makeBookmark(folder)
            let started = operations.start(folder)
            return (true, bookmark, started)
        }.value
        let grantable = result.grantable
        let bookmark = result.bookmark
        let started = result.started
        guard grantable else {
            log.error("not granting folder that is not writable \(path, privacy: .public)")
            return false
        }
        guard generation == captured else {
            if started { await stopScope(folder) }
            return false
        }
        if let bookmark {
            bookmarks[path] = bookmark
            persist()
        }
        if let previous = opened[path] {
            opened[path] = nil
            await stopScope(previous)
        }
        claimedBy[path] = nil
        if started { opened[path] = folder }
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
        generation &+= 1
        bookmarks[path] = nil
        claimedBy[path] = nil
        persist()
        if let url = opened.removeValue(forKey: path) {
            stopInBackground(url)
        }
    }

    func forgetEverything() {
        generation &+= 1
        bookmarks.removeAll()
        claimedBy.removeAll()
        let urls = Array(opened.values)
        opened.removeAll()
        defaults.removeObject(forKey: defaultsKey)
        for url in urls { stopInBackground(url) }
    }

    // MARK: - Preparing

    private func performPrepare(_ folder: URL) async -> Bool {
        let path = Self.key(for: folder)
        if await probe(path) { return true }

        for candidate in Self.selfAndAncestors(of: folder) {
            guard let bookmark = bookmarks[candidate] else { continue }
            if opened[candidate] != nil {
                // Already started once; starting again would add an
                // unbalanced reference that forget() could not release.
                if await probe(path), opened[candidate] != nil {
                    claim(candidate, for: path)
                    return true
                }
                continue
            }
            let outcome = await candidateOutcome(for: candidate, bookmark: bookmark)
            switch outcome {
            case .unavailable, .cancelled:
                continue
            case .opened:
                if await probe(path), opened[candidate] != nil {
                    claim(candidate, for: path)
                    return true
                }
                // This ancestor did not help (or was forgotten while probing);
                // don't hold its scope for nothing.
                await releaseIfUnclaimed(candidate)
            }
        }
        return false
    }

    private func candidateOutcome(for candidate: String, bookmark: Data) async -> CandidateOutcome {
        let captured = generation
        if let flight = inFlightCandidates[candidate], flight.epoch == captured {
            return await flight.task.value
        }
        let id = UUID()
        let task = Task { @MainActor in
            await self.resolveAndOpen(candidate: candidate, bookmark: bookmark, epoch: captured)
        }
        inFlightCandidates[candidate] = (id, captured, task)
        let outcome = await task.value
        if inFlightCandidates[candidate]?.id == id { inFlightCandidates[candidate] = nil }
        return outcome
    }

    private func resolveAndOpen(
        candidate: String, bookmark: Data, epoch captured: UInt64
    ) async -> CandidateOutcome {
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
            return .unavailable
        }
        guard isCurrent(captured), bookmarks[candidate] != nil else {
            return .cancelled
        }
        let url = resolved.url
        let started = await Task.detached(priority: .userInitiated) {
            operations.start(url)
        }.value
        guard started else { return .unavailable }
        guard isCurrent(captured), bookmarks[candidate] != nil else {
            await stopScope(url)
            return .cancelled
        }
        if opened[candidate] == nil {
            opened[candidate] = url
        } else {
            await stopScope(url)
        }
        // Refresh only once the scope is open: a stale bookmark made
        // from a URL we have no access to can fail or lose the scope.
        if resolved.stale {
            let refreshed = await Task.detached(priority: .utility) {
                operations.makeBookmark(url)
            }.value
            guard isCurrent(captured), bookmarks[candidate] != nil else {
                return .cancelled
            }
            if let refreshed {
                bookmarks[candidate] = refreshed
                persist()
            }
        }
        return .opened(url)
    }

    private func isCurrent(_ expected: UInt64) -> Bool {
        generation == expected
    }

    private func claim(_ candidate: String, for target: String) {
        claimedBy[candidate, default: []].insert(target)
    }

    private func releaseIfUnclaimed(_ candidate: String) async {
        guard claimedBy[candidate]?.isEmpty ?? true else { return }
        guard let url = opened.removeValue(forKey: candidate) else { return }
        await stopScope(url)
    }

    private func probe(_ path: String) async -> Bool {
        let probe = operations.probe
        return await Task.detached(priority: .userInitiated) { probe(path) }.value
    }

    private func stopScope(_ url: URL) async {
        let stop = operations.stop
        await Task.detached(priority: .utility) { stop(url) }.value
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
