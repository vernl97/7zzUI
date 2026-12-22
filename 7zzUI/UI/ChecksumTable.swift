//
//  ChecksumTable.swift
//  7zzUI
//
//  The checksums themselves: one row per file, one column per method.
//

import AppKit
import SevenZipCore
import SwiftUI
import UniformTypeIdentifiers

struct ChecksumTable: View {
    let report: HashReport
    @Binding var selection: Set<HashReport.Item.ID>
    let isMatch: (HashReport.Item, String) -> Bool
    let canReveal: Bool
    let copyDigest: (Set<HashReport.Item.ID>, String) -> Void
    let copyNames: (Set<HashReport.Item.ID>) -> Void
    let revealInFinder: (Set<HashReport.Item.ID>) -> Void
    /// Filtered once, when the table is made for a report, instead of on
    /// every render of `body`.
    let files: [HashReport.Item]
    let methodColumns: [(offset: Int, element: String)]

    init(
        report: HashReport,
        selection: Binding<Set<HashReport.Item.ID>>,
        isMatch: @escaping (HashReport.Item, String) -> Bool,
        canReveal: Bool,
        copyDigest: @escaping (Set<HashReport.Item.ID>, String) -> Void,
        copyNames: @escaping (Set<HashReport.Item.ID>) -> Void,
        revealInFinder: @escaping (Set<HashReport.Item.ID>) -> Void
    ) {
        self.report = report
        _selection = selection
        self.isMatch = isMatch
        self.canReveal = canReveal
        self.copyDigest = copyDigest
        self.copyNames = copyNames
        self.revealInFinder = revealInFinder
        files = report.items.filter { !$0.isDirectory }
        methodColumns = Array(report.methods.enumerated())
    }

    var body: some View {
        Table(files, selection: $selection) {
            TableColumn("Name") { item in
                Text(item.path)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(item.path)
            }
            .width(min: 140, ideal: 220)
            TableColumn("Size") { item in
                Text(Display.bytes(item.size))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 80)
            .alignment(.trailing)
            TableColumnForEach(methodColumns, id: \.offset) { position, method in
                TableColumn(method) { item in
                    DigestCell(
                        digest: position < item.digests.count ? item.digests[position] : "",
                        isMatch: isMatch(item, method))
                }
                .width(min: 80, ideal: method.hasPrefix("CRC") || method == "XXH64" ? 150 : 320)
            }
        }
        .finderTableStyle()
        // ⌘C and the Edit menu copy the selected rows; ⌘A selects all.
        .onCopyCommand {
            let rows = files.filter { selection.contains($0.id) }
            guard !rows.isEmpty else { return [] }
            return [
                NSItemProvider(
                    object: ChecksumModel.text(
                        of: HashReport(
                            methods: report.methods, items: rows, dataSums: [], files: UInt64(rows.count),
                            bytes: rows.reduce(0) { $0 + $1.size }, failures: [])) as NSString)
            ]
        }
        .contextMenu(forSelectionType: HashReport.Item.ID.self) { ids in
            if !ids.isEmpty {
                ForEach(report.methods, id: \.self) { method in
                    Button(report.methods.count == 1 ? "Copy Checksum" : "Copy \(method) Checksum") {
                        copyDigest(ids, method)
                    }
                }
                Button("Copy Name") { copyNames(ids) }
                if canReveal {
                    Divider()
                    Button("Show in Finder") { revealInFinder(ids) }
                }
            }
        }
        .overlay {
            if files.isEmpty {
                ContentUnavailableView(
                    "No files", systemImage: "doc",
                    description: Text("There was nothing to checksum."))
            }
        }
    }
}

private struct DigestCell: View {
    let digest: String
    let isMatch: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text(digest)
                .font(.body.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
            if isMatch {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel("Matches")
            }
        }
        .help(digest)
    }
}
