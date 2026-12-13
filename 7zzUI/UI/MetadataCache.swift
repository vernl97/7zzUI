//
//  MetadataCache.swift
//  7zzUI
//
//  Metadata read once per gathered URL, pruned as the list changes.
//

import AppKit
import QuickLook
import SwiftUI

/// Metadata read once per gathered URL. A class so that `body` can fill it:
/// a @State dictionary can't be written during a render, and reading the
/// disk on every render made scrolling and sorting visibly slower.
///
/// Nonisolated and lock-protected because `MainList` prewarms it from a
/// detached task while the main actor reads it: values are immutable once
/// inserted, and the slow disk/icon work happens outside the lock.
nonisolated final class MetadataCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [URL: StagedFileMetadata] = [:]

    func metadata(for url: URL) -> StagedFileMetadata {
        lock.lock()
        let known = entries[url]
        lock.unlock()
        if let known { return known }
        let made = StagedFileMetadata(url: url)
        lock.lock()
        defer { lock.unlock() }
        if let known = entries[url] { return known }
        entries[url] = made
        return made
    }

    /// Fills in every missing entry. Meant for a detached task, so gathering
    /// thousands of files never stalls a render on `resourceValues` or icon
    /// lookups; already-known URLs are just dictionary hits.
    func prewarm(_ urls: [URL]) {
        for url in urls {
            _ = metadata(for: url)
        }
    }

    /// Whether every URL already has an entry, so rebuilding rows needs no
    /// disk or icon work and can stay synchronous.
    func containsAll(_ urls: [URL]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return urls.allSatisfy { entries[$0] != nil }
    }

    func prune(keeping urls: Set<URL>) {
        lock.lock()
        defer { lock.unlock() }
        entries = entries.filter { urls.contains($0.key) }
    }
}
