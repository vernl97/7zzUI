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
final class MetadataCache {
    private var entries: [URL: StagedFileMetadata] = [:]

    func metadata(for url: URL) -> StagedFileMetadata {
        if let known = entries[url] { return known }
        let made = StagedFileMetadata(url: url)
        entries[url] = made
        return made
    }

    func prune(keeping urls: Set<URL>) {
        entries = entries.filter { urls.contains($0.key) }
    }
}
