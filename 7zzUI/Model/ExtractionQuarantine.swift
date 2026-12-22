//
//  ExtractionQuarantine.swift
//  7zzUI
//
//  Which files an extraction wrote, so they inherit the archive's quarantine.
//

import Darwin
import Foundation
import SevenZipCore
import SevenZipKit

/// Carries a downloaded archive's quarantine attribute onto what it extracts.
///
/// A whole extraction lands in a folder of its own (or as the lone root it
/// unpacked), so its result can be stamped as a tree. A browser selection
/// goes into a folder that may already hold the person's files, and the
/// engine may skip, replace or rename around them: this records what was
/// there first, and stamps only what the extraction actually wrote.
nonisolated struct ExtractionQuarantine: Sendable {
    private enum Scope: Sendable {
        case whole(URL)
        case selection(entries: [Entry], parents: [Parent], policy: SZKOverwritePolicy)
    }

    private struct Entry: Sendable {
        let url: URL
        let before: FileState?
    }

    private struct Parent: Sendable {
        let url: URL
        let namesBefore: Set<String>
    }

    /// Only ever compared, so nothing but the synthesized `==` reads these.
    private struct FileState: Equatable, Sendable {
        let mode: mode_t  // periphery:ignore
        let device: dev_t  // periphery:ignore
        let inode: ino_t  // periphery:ignore
        let size: off_t  // periphery:ignore
        let seconds: Int  // periphery:ignore
        let nanoseconds: Int  // periphery:ignore

        static func read(_ url: URL) -> FileState? {
            var info = stat()
            guard lstat(url.path(percentEncoded: false), &info) == 0 else { return nil }
            return FileState(
                mode: info.st_mode, device: info.st_dev, inode: info.st_ino,
                size: info.st_size, seconds: Int(info.st_mtimespec.tv_sec),
                nanoseconds: Int(info.st_mtimespec.tv_nsec))
        }
    }

    private let value: Quarantine.Properties
    private let scope: Scope

    /// Everything below `url` came from the extraction.
    static func whole(_ value: Quarantine.Properties, at url: URL) -> ExtractionQuarantine {
        ExtractionQuarantine(value: value, scope: .whole(url))
    }

    /// A selection written into an existing destination, with the paths the
    /// engine will place there relative to it.
    static func selection(
        _ value: Quarantine.Properties, destination: URL, relativePaths: [String],
        policy: SZKOverwritePolicy
    ) -> ExtractionQuarantine {
        var seen: Set<String> = []
        var entries: [Entry] = []
        var conflictParents: [URL] = []
        var seenParents: Set<String> = []

        for relative in relativePaths {
            guard isValid(relative), seen.insert(relative).inserted else { continue }
            let url = destination.appending(path: relative)
            let before = FileState.read(url)
            entries.append(Entry(url: url, before: before))
            // Only a collision renames the incoming entry to a sibling name,
            // and only "keep both" does it.
            if before != nil, policy == .autoRename {
                let parent = url.deletingLastPathComponent()
                let key = parent.path(percentEncoded: false)
                if seenParents.insert(key).inserted { conflictParents.append(parent) }
            }
        }

        let parents = conflictParents.compactMap { parent -> Parent? in
            guard
                let names = try? FileManager.default.contentsOfDirectory(
                    atPath: parent.path(percentEncoded: false))
            else { return nil }
            return Parent(url: parent, namesBefore: Set(names))
        }
        return ExtractionQuarantine(
            value: value, scope: .selection(entries: entries, parents: parents, policy: policy))
    }

    /// Runs `extraction` and stamps what it wrote, however it ended: a failed
    /// or cancelled run leaves the files it got to on disk.
    // periphery:ignore:parameters isolation - read by the compiler: it runs this on the caller's actor
    static func stamping<Result: Sendable>(
        _ quarantine: ExtractionQuarantine?,
        isolation: isolated (any Actor)? = #isolation,
        _ extraction: () async throws -> Result
    ) async throws -> Result {
        do {
            let result = try await extraction()
            await quarantine?.apply()
            return result
        } catch {
            await quarantine?.apply(completed: false)
            throw error
        }
    }

    /// Stamps what the extraction wrote, off the main actor so a large tree
    /// does not hold up the window. Detached, so a cancelled job still stamps.
    /// An extraction that did not complete may never have reached a file it
    /// was going to replace, so there only a changed one counts as written.
    func apply(completed: Bool = true) async {
        await Task.detached(priority: .utility) {
            self.applyNow(completed: completed)
        }.value
    }

    private func applyNow(completed: Bool) {
        switch scope {
        case .whole(let url):
            Quarantine.apply(value, to: url)
        case .selection(let entries, let parents, let policy):
            var recursive: Set<URL> = []
            var direct: Set<URL> = []
            for entry in entries {
                if policy == .overwrite {
                    guard let after = FileState.read(entry.url) else { continue }
                    if entry.before == nil {
                        recursive.insert(entry.url)
                    } else if completed || after != entry.before {
                        direct.insert(entry.url)
                    }
                } else if entry.before == nil {
                    if FileState.read(entry.url) != nil { recursive.insert(entry.url) }
                } else if let after = FileState.read(entry.url), after != entry.before {
                    direct.insert(entry.url)
                }
            }
            if policy == .autoRename {
                for parent in parents {
                    let path = parent.url.path(percentEncoded: false)
                    guard let namesAfter = try? FileManager.default.contentsOfDirectory(atPath: path)
                    else { continue }
                    for name in Set(namesAfter).subtracting(parent.namesBefore) {
                        recursive.insert(parent.url.appendingPathComponent(name))
                    }
                }
            }
            for url in Self.recursiveRoots(of: recursive) { Quarantine.apply(value, to: url) }
            for url in direct { Quarantine.applyDirect(value, to: url) }
        }
    }

    /// Stamping a newly created folder already reaches everything below it, so
    /// only the shallowest roots of `urls` need a recursive walk.
    private static func recursiveRoots(of urls: Set<URL>) -> [URL] {
        let ordered = urls.sorted { lhs, rhs in
            let left = lhs.pathComponents.count
            let right = rhs.pathComponents.count
            return left == right
                ? lhs.path(percentEncoded: false) < rhs.path(percentEncoded: false)
                : left < right
        }
        var roots: [URL] = []
        var directories: Set<String> = []
        for url in ordered {
            let path = url.path(percentEncoded: false)
            var ancestor = url.deletingLastPathComponent()
            var covered = false
            while true {
                let ancestorPath = ancestor.path(percentEncoded: false)
                if directories.contains(ancestorPath) {
                    covered = true
                    break
                }
                let parent = ancestor.deletingLastPathComponent()
                if parent == ancestor { break }
                ancestor = parent
            }
            guard !covered else { continue }
            roots.append(url)
            var info = stat()
            if lstat(path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) {
                directories.insert(path)
            }
        }
        return roots
    }

    private static func isValid(_ relative: String) -> Bool {
        guard !relative.isEmpty, !relative.hasPrefix("/") else { return false }
        return !relative.split(separator: "/", omittingEmptySubsequences: false)
            .contains { $0 == ".." || $0 == "." || $0.isEmpty }
    }
}
