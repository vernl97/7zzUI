//
//  ChecksumCompareBar.swift
//  7zzUI
//
//  The controls for finding a pasted checksum among the results: the
//  methods to compute, the field to paste into, and the status line
//  that reports the match.
//

import AppKit
import SevenZipCore
import SwiftUI
import UniformTypeIdentifiers

extension Bindable where Value == ChecksumModel {
    subscript(selected method: String) -> Binding<Bool> {
        Binding<Bool>(
            get: { wrappedValue.methods.contains(method) },
            set: { isOn in
                guard isOn != wrappedValue.methods.contains(method) else { return }
                wrappedValue.toggle(method)
            })
    }
}

struct ChecksumMethodsMenu: View {
    @Bindable var model: ChecksumModel

    var body: some View {
        Menu {
            ForEach(ChecksumModel.availableMethods, id: \.self) { method in
                Toggle(method, isOn: $model[selected: method])
            }
        } label: {
            // A fixed label: one that listed the methods chosen would grow
            // with every method added.
            Label("Checksums", systemImage: "number")
                .labelStyle(.titleAndIcon)
        }
        .fixedSize()
        .help(model.methods.joined(separator: ", "))
    }
}

struct ChecksumExpectedField: View {
    @Binding var expected: String
    let isToolbar: Bool

    var body: some View {
        // A toolbar draws its own field; only the sheet's bar needs a border.
        TextField("Paste a checksum to compare", text: $expected)
            .font(.body.monospaced())
            .textFieldStyle(.automatic)
            .modifier(BorderedUnlessInToolbar(isToolbar: isToolbar))
    }
}

private struct BorderedUnlessInToolbar: ViewModifier {
    let isToolbar: Bool

    func body(content: Content) -> some View {
        if isToolbar { content } else { content.roundedTextFieldStyle() }
    }
}

struct ChecksumComparisonLabel: View {
    let matches: [(item: HashReport.Item.ID, method: String)]?
    let report: HashReport?

    var body: some View {
        if let matches, let report {
            if let first = matches.first {
                let name = report.items.first { $0.id == first.item }?.path ?? ""
                Label(
                    "Matches \((name as NSString).lastPathComponent) (\(first.method))",
                    systemImage: "checkmark.seal.fill"
                )
                .lineLimit(1)
            } else {
                Label("No match", systemImage: "xmark.seal.fill")
            }
        }
    }
}

/// A status bar as the Finder's: small secondary text. Saving and
/// copying are menu commands; a sheet has no menu of its own, so only
/// there do they keep a button.
struct ChecksumFooter: View {
    let report: HashReport?
    let matches: [(item: HashReport.Item.ID, method: String)]?
    let onClose: (() -> Void)?
    let onSave: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let report {
                // Next to the totals rather than by the field, which may be
                // in the toolbar.
                Text("\(Display.count(report.files, .file)), \(Display.bytes(report.bytes))")
                    .help(
                        report.files > 1 && !report.dataSums.isEmpty
                            ? String(localized: "Sum of data (\(report.methods.first ?? "")): \(report.dataSums[0])")
                            : "")
                if !report.failures.isEmpty {
                    Label("\(report.failures.count) could not be read", systemImage: "exclamationmark.triangle")
                        .help(report.failures.map(\.archiveDescription).joined(separator: "\n"))
                }
            }
            ChecksumComparisonLabel(matches: matches, report: report)
            Spacer(minLength: 0)
            if let onClose {
                Button("Save…", action: onSave)
                    .disabled(report == nil)
                Button("Done", action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, onClose == nil ? 6 : 10)
    }
}
