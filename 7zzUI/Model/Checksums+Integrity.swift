//
//  Checksums+Integrity.swift
//  7zzUI
//
//  The integrity report a test produces.
//

import AppKit
import Foundation
import Observation
import SevenZipCore
import SevenZipKit

// MARK: - Integrity

/// What testing an archive found, entry by entry.
nonisolated struct TestReport: Sendable, Identifiable {
    struct Row: Sendable, Identifiable {
        let id: Int
        let path: String
        let size: UInt64
        /// CRC32 as decoded; empty for a folder or an entry that failed.
        let checksum: String
        /// `nil` when the entry decoded and matched.
        let problem: String?
    }

    let id = UUID()
    let archiveName: String
    let date: Date
    let rows: [Row]
    /// Problems not tied to one entry — the archive's end missing, say.
    let generalProblems: [String]

    /// Computed once in `init`: SwiftUI bodies read these on every render,
    /// and rescanning every row each time made large reports jank.
    let failedCount: Int
    let byteCount: UInt64
    var fileCount: Int { rows.count }
    var isHealthy: Bool { failedCount == 0 }

    /// Builds the report off the main actor: a large archive can mean
    /// hundreds of thousands of rows to collect. Cancellation propagates into
    /// the detached build so a stopped test never installs a stale report.
    nonisolated static func build(
        archiveName: String, report: HashReport, date: Date = .now
    ) async throws -> TestReport {
        let build = Task.detached(priority: .userInitiated) {
            try TestReport(archiveName: archiveName, report: report, date: date)
        }
        return try await withTaskCancellationHandler {
            try await build.value
        } onCancel: {
            build.cancel()
        }
    }

    /// Built from a CRC32 pass over the archive.
    init(archiveName: String, report: HashReport, date: Date = .now) throws {
        try Task.checkCancellation()
        self.archiveName = archiveName
        self.date = date
        var problems: [String: String] = [:]
        var general: [String] = []
        for failure in report.failures {
            try Task.checkCancellation()
            let reason = failure.archiveDescription
            if let path = failure.userInfo[NSFilePathErrorKey] as? String {
                problems[path] = reason
            } else {
                general.append(reason)
            }
        }
        var rows: [Row] = []
        var seen = Set<String>()
        for item in report.items where !item.isDirectory {
            try Task.checkCancellation()
            seen.insert(item.path)
            let problem = problems[item.path]
            rows.append(
                Row(
                    id: rows.count, path: item.path, size: item.size,
                    checksum: problem == nil ? (item.digests.first ?? "") : "",
                    problem: problem))
        }
        // An entry that failed before it produced any data never reaches
        // the hash; it still belongs in the report.
        let unseen = problems.filter { !seen.contains($0.key) }
            .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
        for (path, reason) in unseen {
            try Task.checkCancellation()
            rows.append(Row(id: rows.count, path: path, size: 0, checksum: "", problem: reason))
        }
        self.rows = rows
        generalProblems = general
        var failed = general.count
        var bytes: UInt64 = 0
        for row in rows {
            try Task.checkCancellation()
            if row.problem != nil { failed += 1 }
            bytes = bytes.addingSaturated(row.size)
        }
        failedCount = failed
        byteCount = bytes
    }

    var summary: String {
        if isHealthy {
            if fileCount == 1 { return String(localized: "The file is intact (\(Display.bytes(byteCount))).") }
            return String(
                localized: "All \(Display.count(UInt64(fileCount), .file)) are intact (\(Display.bytes(byteCount))).")
        }
        return String(
            localized: "\(Display.count(UInt64(failedCount), .problem)) in \(Display.count(UInt64(fileCount), .file)).")
    }

    /// Plain text, for saving next to the archive or pasting into a ticket.
    var text: String {
        var lines = [
            String(localized: "7zzUI integrity report"),
            String(localized: "Archive: \(archiveName)"),
            String(localized: "Tested: \(date.formatted(date: .long, time: .standard))"),
            String(localized: "Result: \(summary)"), "",
        ]
        lines += generalProblems.map { "ERROR  \($0)" }
        for row in rows {
            if let problem = row.problem {
                lines.append("ERROR  \(row.path) — \(problem)")
            } else {
                lines.append("OK     \(row.checksum)  \(row.path)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    @MainActor
    func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = String(localized: "\(archiveName) test report.txt")
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let report = self
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try report.text.write(to: url, atomically: true, encoding: .utf8)
                }.value
            } catch {
                // The panel has closed by now; without this the person would
                // believe the report was saved.
                let alert = NSAlert(error: error)
                alert.messageText = String(localized: "The report could not be saved.")
                alert.runModal()
            }
        }
    }
}
