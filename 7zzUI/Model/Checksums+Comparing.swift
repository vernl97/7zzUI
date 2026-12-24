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

/// A report with the views the checksum window uses, built off the main
/// actor once per report instead of on every render or keystroke.
nonisolated struct PreparedChecksumReport: Sendable {
    let report: HashReport
    let files: [HashReport.Item]
    /// Lowercased digest → every (item, method) carrying it, in report order.
    let digestIndex: [String: [(item: HashReport.Item.ID, method: String)]]

    init(_ report: HashReport) throws {
        try Task.checkCancellation()
        self.report = report
        var files: [HashReport.Item] = []
        files.reserveCapacity(report.items.count)
        for item in report.items {
            try Task.checkCancellation()
            if !item.isDirectory { files.append(item) }
        }
        self.files = files
        var index: [String: [(item: HashReport.Item.ID, method: String)]] = [:]
        for item in report.items {
            try Task.checkCancellation()
            for (position, digest) in item.digests.enumerated() where position < report.methods.count {
                index[digest.lowercased(), default: []].append((item.id, report.methods[position]))
            }
        }
        digestIndex = index
    }

    /// Builds the precomputed views off the main actor, cancelling the detached
    /// build when the caller is cancelled and never returning a partial index.
    nonisolated static func build(_ report: HashReport) async throws -> PreparedChecksumReport {
        let build = Task.detached(priority: .userInitiated) {
            try PreparedChecksumReport(report)
        }
        return try await withTaskCancellationHandler {
            try await build.value
        } onCancel: {
            build.cancel()
        }
    }
}

extension ChecksumModel {
    // MARK: - Comparing

    /// The pasted checksum without the decoration it tends to come with:
    /// spaces, a `sha256:` prefix, a trailing file name as `shasum` prints,
    /// a leading one as `md5`, `openssl` and `shasum --tag` do, or the digits
    /// in groups.
    nonisolated static func normalized(_ checksum: String) -> String {
        var text = checksum.trimmingCharacters(in: .whitespacesAndNewlines)
        // `MD5 (disk.iso) = d41d…`, `SHA2-256(disk.iso)= …`, `SHA-256 = …`.
        // Up to the last `) =`: the name may hold its own.
        if let tag = text.prefixMatch(of: #/[A-Za-z0-9\-\/]+\s*(\(.*\))?\s*=\s*/#) {
            text = String(text[tag.range.upperBound...])
        } else if let label = text.prefixMatch(of: #/[A-Za-z0-9\-\/]+:\s+/#) {
            text = String(text[label.range.upperBound...])
        }
        let groups = text.split { $0.isWhitespace || $0 == ":" }
        if groups.count >= 4, let length = groups.first?.count,
            groups.allSatisfy({ $0.count == length && $0.allSatisfy(\.isHexDigit) })
        {
            return groups.joined().lowercased()
        }
        if let first = text.split(whereSeparator: \.isWhitespace).first { text = String(first) }
        if let colon = text.lastIndex(of: ":") { text = String(text[text.index(after: colon)...]) }
        return text.lowercased()
    }

    /// Rebuilds the cached matches from the precomputed digest index. Called
    /// from the `didSet` of `expected` and `report`, so typing a checksum is
    /// one dictionary lookup rather than lowercasing every digest again.
    func recomputeMatches() {
        let wanted = Self.normalized(expected)
        guard !wanted.isEmpty, report != nil else {
            cachedMatches = nil
            if !matchedMethodsByItem.isEmpty { matchedMethodsByItem = [:] }
            return
        }
        let found = digestIndex[wanted] ?? []
        cachedMatches = found
        var byItem: [HashReport.Item.ID: Set<String>] = [:]
        byItem.reserveCapacity(found.count)
        for hit in found {
            byItem[hit.item, default: []].insert(hit.method)
        }
        if matchedMethodsByItem != byItem { matchedMethodsByItem = byItem }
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
