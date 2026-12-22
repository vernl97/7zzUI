//
//  ChecksumTestReportView.swift
//  7zzUI
//
//  The integrity report a test produces, entry by entry.
//

import AppKit
import SevenZipCore
import SwiftUI
import UniformTypeIdentifiers

/// An archive's health, entry by entry.
struct TestReportView: View {
    let report: TestReport
    let onClose: () -> Void
    private let problemRows: [TestReport.Row]
    @State private var showsOnlyProblems = false
    // periphery:ignore - only written through the Table binding; it is what keeps rows selectable
    @State private var selection: Set<TestReport.Row.ID> = []

    init(report: TestReport, onClose: @escaping () -> Void) {
        self.report = report
        self.onClose = onClose
        problemRows = report.rows.filter { $0.problem != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: report.isHealthy ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(report.isHealthy ? Color.green : Color.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(report.archiveName)
                        .font(.headline)
                    Text(report.summary)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !report.isHealthy {
                    Picker("Show", selection: $showsOnlyProblems) {
                        Text("All").tag(false)
                        Text("Problems").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }

            ForEach(report.generalProblems.indices, id: \.self) { index in
                Label(report.generalProblems[index], systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
            }

            Table(
                showsOnlyProblems ? problemRows : report.rows,
                selection: $selection
            ) {
                TableColumn("Status") { row in
                    Label(
                        row.problem == nil ? "Intact" : "Damaged",
                        systemImage: row.problem == nil ? "checkmark.circle.fill" : "xmark.octagon.fill"
                    )
                    .symbolRenderingMode(.multicolor)
                    .help(row.problem ?? "")
                }
                .width(min: 80, ideal: 100)
                TableColumn("Name") { row in
                    Text(row.path).lineLimit(1).truncationMode(.head).help(row.path)
                }
                TableColumn("Size") { row in
                    Text(Display.bytes(row.size)).monospacedDigit().foregroundStyle(.secondary)
                }
                .width(min: 60, ideal: 80)
                .alignment(.trailing)
                TableColumn("CRC32") { row in
                    Text(row.checksum).font(.body.monospaced()).foregroundStyle(.secondary)
                }
                .width(min: 90, ideal: 110)
                TableColumn("Problem") { row in
                    Text(row.problem ?? "").lineLimit(1).help(row.problem ?? "")
                }
                .width(min: 90, ideal: 160)
            }
            .finderTableStyle()
            .frame(minHeight: 220)

            HStack {
                Text("Tested \(report.date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Save Report…") { report.save() }
                Button("Done", action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 520, idealWidth: 640, minHeight: 340, idealHeight: 460)
    }
}
