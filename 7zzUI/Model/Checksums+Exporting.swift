//
//  Checksums+Exporting.swift
//  7zzUI
//
//  Exporting a checksum report: copying, revealing and saving.
//

import AppKit
import Foundation
import Observation
import SevenZipKit

extension ChecksumModel {
    // MARK: - Exporting

    /// The report as `shasum` and friends write it: one section per method,
    /// `digest  path` per file. Reads back with `shasum -c` for SHA methods.
    nonisolated static func text(of report: HashReport) -> String {
        var lines: [String] = []
        for (position, method) in report.methods.enumerated() {
            if report.methods.count > 1 { lines.append("# \(method)") }
            for item in report.items where !item.isDirectory && position < item.digests.count {
                lines.append("\(item.digests[position])  \(item.path)")
            }
            if report.methods.count > 1 { lines.append("") }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func copyDigest(of ids: Set<HashReport.Item.ID>, method: String) {
        guard let report, let position = report.methods.firstIndex(of: method) else { return }
        let digests = report.items.filter { ids.contains($0.id) && position < $0.digests.count }
            .map { $0.digests[position] }
        if !digests.isEmpty { copy(digests.joined(separator: "\n")) }
    }

    func copyNames(of ids: Set<HashReport.Item.ID>) {
        guard let report else { return }
        let names = report.items.filter { ids.contains($0.id) }.map { ($0.path as NSString).lastPathComponent }
        if !names.isEmpty { copy(names.joined(separator: "\n")) }
    }

    /// Only for files on disk; an archive's entries have no place in the Finder.
    func revealInFinder(_ ids: Set<HashReport.Item.ID>) {
        guard let report, case .files(let urls) = source else { return }
        let items = report.items.filter { ids.contains($0.id) }
        guard !items.isEmpty else { return }
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                items.compactMap { item in
                    urls.lazy.compactMap { url -> URL? in
                        [url.appending(path: item.path), url].first {
                            $0.path.hasSuffix(item.path) && FileManager.default.fileExists(atPath: $0.path)
                        }
                    }.first
                }
            }.value
            if !found.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(found) }
        }
    }

    var canReveal: Bool {
        if case .files = source { true } else { false }
    }

    func saveReport() {
        guard let report else { return }
        let panel = NSSavePanel()
        let suffix = methods.count == 1 ? methods[0].lowercased().replacingOccurrences(of: "-", with: "") : "txt"
        panel.nameFieldStringValue = "\(title).\(suffix)"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try Self.text(of: report).write(to: url, atomically: true, encoding: .utf8)
                }.value
            } catch {
                self?.noteSaveFailure(error.localizedDescription)
            }
        }
    }
}
