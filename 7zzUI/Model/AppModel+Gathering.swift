//
//  AppModel+Gathering.swift
//  7zzUI
//
//  Items gathered in the main window, waiting to be compressed or extracted.
//

import AppKit
import Foundation
import Observation
import SevenZipKit
import SwiftUI
import UniformTypeIdentifiers

extension AppModel {
    // MARK: - Gathering items for an archive

    /// Adds dropped items to the ones waiting to be archived, once each.
    func stage(_ urls: [URL]) {
        stagedItems = Self.appending(urls, to: stagedItems)
    }

    func unstage(_ url: URL) {
        stagedItems.removeAll { $0 == url }
    }

    func clearStaged() {
        stagedItems = []
    }

    func compressStaged() {
        let items = stagedItems
        Task { await beginCompression(of: items) }
    }

    // MARK: - Gathering archives to extract

    /// Adds dropped archives to the ones waiting to be extracted, once each.
    func stageArchives(_ urls: [URL]) {
        stagedArchives = Self.appending(urls, to: stagedArchives)
    }

    func unstageArchive(_ url: URL) {
        stagedArchives.removeAll { $0 == url }
    }

    /// Moves staged items from "create archive" to "extract", once each.
    func moveToExtract(_ urls: [URL]) {
        let urls = urls.filter { $0.isFileURL }
        let moving = Set(urls.map(\.standardizedFileURL))
        stagedItems.removeAll { moving.contains($0.standardizedFileURL) }
        stageArchives(urls)
    }

    func clearStagedArchives() {
        stagedArchives = []
    }

    func extractStaged() {
        extract(stagedArchives, inProgressWindow: false)
        stagedArchives = []
    }

    /// `list` and then each file URL in `urls` it does not hold yet.
    private static func appending(_ urls: [URL], to list: [URL]) -> [URL] {
        var list = list
        var seen = Set(list.map(\.standardizedFileURL))
        for url in urls where url.isFileURL {
            if seen.insert(url.standardizedFileURL).inserted { list.append(url) }
        }
        return list
    }
}
