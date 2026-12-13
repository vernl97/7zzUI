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
    /// spaces, a `sha256:` prefix, a trailing file name as `shasum` prints.
    nonisolated static func normalized(_ checksum: String) -> String {
        var text = checksum.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = text.split(whereSeparator: \.isWhitespace).first { text = String(first) }
        if let colon = text.lastIndex(of: ":") { text = String(text[text.index(after: colon)...]) }
        return text.lowercased()
    }

    /// Where the expected checksum turns up: item and method. `nil` while
    /// nothing is pasted; an empty list when it matches nothing.
    var matches: [(item: HashReport.Item.ID, method: String)]? {
        let wanted = Self.normalized(expected)
        guard !wanted.isEmpty, let report else { return nil }
        var found: [(HashReport.Item.ID, String)] = []
        for item in report.items {
            for (position, digest) in item.digests.enumerated() where digest.lowercased() == wanted {
                found.append((item.id, report.methods[position]))
            }
        }
        return found
    }

    func isMatch(_ item: HashReport.Item, method: String) -> Bool {
        matches?.contains { $0.item == item.id && $0.method == method } ?? false
    }
}
