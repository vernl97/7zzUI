//
//  Checksums+Comparing.swift
//  7zzUI
//
//  Finding a pasted checksum among the results.
//

import AppKit
import Foundation
import Observation
import SevenZipKit

extension ChecksumModel {
    // MARK: - Comparing

    /// The pasted checksum without the decoration it tends to come with:
    /// spaces, a `sha256:` prefix, a trailing file name as `shasum` prints,
    /// or a leading one as `md5` and `shasum --tag` do.
    nonisolated static func normalized(_ checksum: String) -> String {
        var text = checksum.trimmingCharacters(in: .whitespacesAndNewlines)
        // `MD5 (disk.iso) = d41d…`. The last one: the name may hold its own.
        if let tag = text.range(of: ") = ", options: .backwards) {
            text = String(text[tag.upperBound...])
        }
        if let first = text.split(whereSeparator: \.isWhitespace).first { text = String(first) }
        if let colon = text.lastIndex(of: ":") { text = String(text[text.index(after: colon)...]) }
        return text.lowercased()
    }

    /// Rebuilds the cached matches. Called from the `didSet` of `expected`
    /// and `report`, so the full scan happens once per change instead of
    /// once per table cell on every render.
    func recomputeMatches() {
        let wanted = Self.normalized(expected)
        guard !wanted.isEmpty, let report else {
            cachedMatches = nil
            matchedMethodsByItem = [:]
            return
        }
        var found: [(item: HashReport.Item.ID, method: String)] = []
        var byItem: [HashReport.Item.ID: Set<String>] = [:]
        for item in report.items {
            for (position, digest) in item.digests.enumerated() where digest.lowercased() == wanted {
                guard position < report.methods.count else { continue }
                let method = report.methods[position]
                found.append((item.id, method))
                byItem[item.id, default: []].insert(method)
            }
        }
        cachedMatches = found
        matchedMethodsByItem = byItem
    }

    /// Where the expected checksum turns up: item and method. `nil` while
    /// nothing is pasted; an empty list when it matches nothing.
    var matches: [(item: HashReport.Item.ID, method: String)]? {
        // Touch the tracked inputs so views reading `matches` still rerender
        // when they change, even though the cached value itself is ignored.
        _ = expected
        _ = report
        return cachedMatches
    }

    /// One dictionary lookup: the scan that used to run per cell now lives
    /// in `recomputeMatches()`.
    func isMatch(_ item: HashReport.Item, method: String) -> Bool {
        matchedMethodsByItem[item.id]?.contains(method) ?? false
    }
}
