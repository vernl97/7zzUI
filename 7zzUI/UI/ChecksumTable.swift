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
    let model: ChecksumModel
    @Binding var selection: Set<HashReport.Item.ID>

    var body: some View {
        if let report = model.report {
            table(report)
        }
    }

    private func table(_ report: HashReport) -> some View {
        let methodColumns = Array(report.methods.enumerated())
        return Table(model.files, selection: $selection) {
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
                        model: model, item: item, method: method,
                        digest: position < item.digests.count ? item.digests[position] : "")
                }
                .width(min: 80, ideal: method.hasPrefix("CRC") || method == "XXH64" ? 150 : 320)
            }
        }
        .finderTableStyle()
        // ⌘C and the Edit menu copy the selected rows; ⌘A selects all.
        .onCopyCommand {
            let rows = model.files.filter { selection.contains($0.id) }
            guard !rows.isEmpty else { return [] }
            return [
                NSItemProvider(
                    object: ChecksumModel.text(
                        of: HashReport(
                            methods: report.methods, items: rows, dataSums: [], files: UInt64(rows.count),
                            bytes: rows.reduce(0) { $0.addingSaturated($1.size) }, failures: [])) as NSString)
            ]
        }
        .contextMenu(forSelectionType: HashReport.Item.ID.self) { ids in
            if !ids.isEmpty {
                ForEach(report.methods, id: \.self) { method in
                    Button(report.methods.count == 1 ? "Copy Checksum" : "Copy \(method) Checksum") {
                        model.copyDigest(of: ids, method: method)
                    }
                }
                Button("Copy Name") { model.copyNames(of: ids) }
                if model.canReveal {
                    Divider()
                    Button("Show in Finder") { model.revealInFinder(ids) }
                }
            }
        }
        .overlay {
            if model.files.isEmpty {
                ContentUnavailableView(
                    "No files", systemImage: "doc",
                    description: Text("There was nothing to checksum."))
            }
        }
    }
}

/// Asks for its own match, so a pasted checksum redraws the cells it marks
/// and not the table.
private struct DigestCell: View {
    let model: ChecksumModel
    let item: HashReport.Item
    let method: String
    let digest: String

    var body: some View {
        HStack(spacing: 4) {
            Text(digest)
                .font(.body.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
            if model.isMatch(item, method: method) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel("Matches")
            }
        }
        .help(digest)
    }
}
