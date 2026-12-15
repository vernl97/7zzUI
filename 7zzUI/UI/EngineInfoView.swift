//
//  EngineInfoView.swift
//  7zzUI
//
//  What the embedded engine can actually do, straight from the engine.
//
//  This began as an early engine smoke screen and has earned a permanent place: the
//  table is the answer to "can it open this?", and it is generated rather
//  than written down, so it cannot drift from the build.
//

import SevenZipKit
import SwiftUI

/// A row in the format table. `SZKFormat` is an Objective-C class and cannot
/// be made `Identifiable` from here without a retroactive conformance, so the
/// view layer keeps its own value type.
// `nonisolated`: the project defaults to MainActor isolation, and these rows
// are built in a property initialiser, which is not.
private nonisolated struct FormatRow: Identifiable {
    let id: Int
    let name: String
    let extensions: String
    let writable: Bool
    let signatureCount: Int

    init(_ format: SZKFormat) {
        id = Int(format.index)
        name = format.name
        extensions =
            format.fileExtensions.isEmpty
            ? "—"
            : format.fileExtensions.joined(separator: " ")
        writable = format.isWritable
        signatureCount = format.signatures.count
    }

    func matches(_ query: String) -> Bool {
        query.isEmpty
            || name.localizedCaseInsensitiveContains(query)
            || extensions.localizedCaseInsensitiveContains(query)
    }
}

struct EngineInfoView: View {
    @State private var query = ""
    @State private var writableOnly = false

    private let rows = SZKEngine.formats.map(FormatRow.init)
    private let writableCount = SZKEngine.writableFormats.count

    private var visibleRows: [FormatRow] {
        rows.filter { (!writableOnly || $0.writable) && $0.matches(query) }
    }

    var body: some View {
        // The table is the window's content plane, edge to edge. What used
        // to be a header above it repeated the window title in a banner of
        // its own; the counts now sit in the subtitle and the filter in the
        // toolbar, beside search, where the window's other commands are.
        Table(visibleRows) {
            TableColumn("Format") { Text($0.name).font(.body.monospaced()) }
            TableColumn("Extensions") { row in
                Text(row.extensions).foregroundStyle(.secondary)
            }
            TableColumn("Mode") { row in
                (row.writable ? Text("read / write") : Text("read"))
                    .foregroundStyle(row.writable ? .primary : .secondary)
            }
            .width(min: 90, ideal: 130)
            TableColumn("Signatures") { row in
                Text(row.signatureCount == 0 ? "—" : "\(row.signatureCount)")
                    .foregroundStyle(.secondary)
            }
            .width(80)
        }
        .finderTableStyle()
        .frame(minWidth: 560, minHeight: 420)
        .navigationSubtitle(subtitle)
        .searchable(text: $query, prompt: "Filter formats")
        .toolbar {
            ToolbarItem {
                Toggle(isOn: $writableOnly) {
                    Label("Writable only", systemImage: "square.and.pencil")
                }
                .help("Writable only")
            }
        }
        .dockConfigurationWindow()
    }

    /// The engine's version and what it reads and writes, under the title.
    private var subtitle: String {
        [
            SZKEngine.upstreamVersion,
            String(localized: "\(rows.count) formats readable"),
            String(localized: "\(writableCount) writable"),
        ]
        .joined(separator: " · ")
    }
}

#Preview {
    EngineInfoView()
}
