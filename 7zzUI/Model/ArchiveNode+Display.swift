//
//  ArchiveNode+Display.swift
//  7zzUI
//
//  How a node describes itself for display.
//

import Foundation
import SevenZipKit
import UniformTypeIdentifiers
import os

// MARK: - Display

nonisolated extension ArchiveNode {
    /// `rwxr-xr-x`, prefixed `d` or `l` like `ls -l`. Only the low nine
    /// permission bits show, so the nine-character body is one of 512
    /// prebuilt strings, indexed by those bits.
    var permissionsDescription: String {
        guard let mode = posixPermissions else { return "" }
        let body = DisplayDescriptionCache.permissionTriples[Int(mode & 0o777)]
        return (isDirectory ? "d" : (isSymbolicLink ? "l" : "-")) + body
    }

    /// CRC32 as 7-Zip prints it: eight uppercase hex digits, two per byte
    /// from a prebuilt table instead of formatting per row.
    var checksumDescription: String {
        guard let checksum else { return "" }
        let pairs = DisplayDescriptionCache.hexPairs
        return pairs[Int(checksum >> 24)] + pairs[Int((checksum >> 16) & 0xFF)]
            + pairs[Int((checksum >> 8) & 0xFF)] + pairs[Int(checksum & 0xFF)]
    }

    var ratioDescription: String {
        guard let ratio else { return "" }
        let scaled = ratio * 100
        guard scaled.isFinite, scaled <= 9e15 else {
            return ratio.formatted(.percent.precision(.fractionLength(0)))
        }
        // A 0-fraction percent format is fully decided by the rounded
        // percent — the formatter rounds half to even, as here — so the
        // formatted string is cached by that integer instead of paying for
        // a formatter per row of a column full of similar ratios. The
        // stored text is the formatter's own, so it never drifts.
        let percent = Int(scaled.rounded(.toNearestOrEven))
        if let cached = DisplayDescriptionCache.byPercent.withLock({ $0[percent] }) {
            return cached
        }
        let text = ratio.formatted(.percent.precision(.fractionLength(0)))
        DisplayDescriptionCache.byPercent.withLock { cache in
            if cache.count < 1024 {
                cache[percent] = text
            }
        }
        return text
    }

    var kindDescription: String {
        if isDirectory {
            return DisplayDescriptionCache.folder
        }
        if isSymbolicLink {
            return DisplayDescriptionCache.alias
        }
        let ext = lowercasedFileExtension
        guard !ext.isEmpty else { return DisplayDescriptionCache.document }
        if let cached = DisplayDescriptionCache.byExtension.withLock({ $0[ext] }) {
            return cached
        }
        let text =
            UTType(filenameExtension: ext)?.localizedDescription
            ?? DisplayDescriptionCache.document
        DisplayDescriptionCache.byExtension.withLock { cache in
            // Starting over when full, not refusing: made-up extensions would
            // otherwise lock the real ones out for as long as the app runs.
            if cache.count >= DisplayDescriptionCache.extensionLimit { cache.removeAll(keepingCapacity: true) }
            cache[ext] = text
        }
        return text
    }
}

/// UTType lookups and percent formatting are per-extension and per-percent
/// facts, not per-node ones, and a browser redraws thousands of rows: both
/// are resolved once and kept in thread-safe caches. The locks are
/// `OSAllocatedUnfairLock` because this is read from the nonisolated node
/// on whatever actor happens to draw.
private nonisolated enum DisplayDescriptionCache {
    static let folder = UTType.folder.localizedDescription ?? String(localized: "Folder")
    static let alias = UTType.symbolicLink.localizedDescription ?? String(localized: "Alias")
    static let document = String(localized: "Document")
    static let extensionLimit = 2048
    static let byExtension = OSAllocatedUnfairLock<[String: String]>(uncheckedState: [:])
    static let byPercent = OSAllocatedUnfairLock<[Int: String]>(uncheckedState: [:])
    /// The nine permission characters for each value of the low nine bits.
    static let permissionTriples: [String] = (0..<512).map { mask in
        var result = ""
        result.reserveCapacity(9)
        for position in 0..<9 {
            let symbol: Character = position % 3 == 0 ? "r" : (position % 3 == 1 ? "w" : "x")
            result.append(mask & (0o400 >> position) != 0 ? symbol : "-")
        }
        return result
    }
    /// Two uppercase hex digits (zero-padded) for each byte value.
    static let hexPairs: [String] = (0..<256).map { byte in
        let digits = String(byte, radix: 16, uppercase: true)
        return byte < 16 ? "0" + digits : digits
    }
}
