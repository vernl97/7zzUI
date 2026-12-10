//
//  ChecksumView.swift
//  7zzUI
//
//  Checksums, one column per method, and a field to paste the one a
//  download page printed.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A window of its own, for files on disk.
struct ChecksumWindow: View {
    @State private var model: ChecksumModel

    init(target: ChecksumTarget) {
        _model = State(initialValue: ChecksumModel(source: .files(target.urls)))
    }

    var body: some View {
        ChecksumView(model: model)
            .frame(minWidth: 640, minHeight: 320)
            // The file as the title and what the window shows under it, as
            // Preview and Xcode do.
            .navigationTitle(model.title)
            .navigationSubtitle(Text("Checksums"))
            // onDrop rather than dropDestination: the providers carry the
            // sandbox extension for a Finder drop, which a decoded URL loses.
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                Task {
                    let urls = await fileURLs(from: providers)
                    if !urls.isEmpty { model.replace(with: urls) }
                }
                return !providers.isEmpty
            }
    }
}

/// What File ▸ Save Checksums… acts on.
struct ChecksumActions {
    let canSave: Bool
    let save: () -> Void
}

private struct ChecksumActionsKey: FocusedValueKey {
    typealias Value = ChecksumActions
}

extension FocusedValues {
    var checksumActions: ChecksumActions? {
        get { self[ChecksumActionsKey.self] }
        set { self[ChecksumActionsKey.self] = newValue }
    }
}

struct ChecksumView: View {
    @Bindable var model: ChecksumModel
    var onClose: (() -> Void)?
    @State private var selection: Set<HashReport.Item.ID> = []

    /// In a window of its own the choice of methods and the field to paste
    /// into are commands on what the window shows, so they go in its
    /// toolbar. A sheet has no toolbar, and keeps them in a bar on top.
    private var hasToolbar: Bool { onClose == nil }

    var body: some View {
        results
            .edgeBar(.top, isPresent: !hasToolbar) {
                HStack(spacing: 10) {
                    methodsMenu
                    expectedField
                }
                .padding(10)
            }
            .edgeBar(.bottom) { footer }
            .toolbar {
                if hasToolbar {
                    ToolbarItem { methodsMenu }
                    ToolbarItem { expectedField.frame(width: 300) }
                }
            }
            .focusedSceneValue(
                \.checksumActions,
                ChecksumActions(
                    canSave: model.report != nil,
                    save: { model.saveReport() })
            )
            .task { if model.report == nil { model.run() } }
            .onChange(of: model.methods) { model.run() }
            .onChange(of: model.report?.items.count) { selection = [] }
            // The match is found by selecting it rather than by colouring it.
            .onChange(of: model.matches?.first?.item) { _, item in
                if let item { selection = [item] }
            }
            .onDisappear { model.cancel() }
    }

    private var methodsMenu: some View {
        Menu {
            ForEach(ChecksumModel.availableMethods, id: \.self) { method in
                Toggle(
                    method,
                    isOn: Binding(
                        get: { model.methods.contains(method) },
                        set: { _ in model.toggle(method) }))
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

    private var expectedField: some View {
        // A toolbar draws its own field; only the sheet's bar needs a border.
        TextField("Paste a checksum to compare", text: $model.expected)
            .font(.body.monospaced())
            .textFieldStyle(.automatic)
            .modifier(BorderedUnlessInToolbar(isToolbar: hasToolbar))
    }

    @ViewBuilder
    private var comparison: some View {
        if let matches = model.matches, let report = model.report {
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

    @ViewBuilder
    private var results: some View {
        if let report = model.report {
            let files = report.items.filter { !$0.isDirectory }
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
                TableColumnForEach(Array(report.methods.enumerated()), id: \.offset) { position, method in
                    TableColumn(method) { item in
                        DigestCell(
                            digest: position < item.digests.count ? item.digests[position] : "",
                            isMatch: model.isMatch(item, method: method))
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
                if files.isEmpty {
                    ContentUnavailableView(
                        "No files", systemImage: "doc",
                        description: Text("There was nothing to checksum."))
                }
            }
        } else if let problem = model.problem {
            ContentUnavailableView {
                Label("Could not compute checksums", systemImage: "exclamationmark.triangle")
            } description: {
                Text(problem)
            } actions: {
                Button("Try Again") { model.run() }
            }
        } else if model.wasStopped {
            ContentUnavailableView {
                Label("Stopped", systemImage: "stop.circle")
            } description: {
                Text("The checksums were not finished.")
            } actions: {
                Button("Start Again") { model.run() }
            }
        } else {
            VStack(spacing: 10) {
                ProgressView(value: model.fractionCompleted)
                    .frame(width: 240)
                    .accessibilityLabel(Text("Checksums — \(model.title)"))
                Group {
                    if model.totalBytes > 0 {
                        Text("\(Display.bytes(model.completedBytes)) of \(Display.bytes(model.totalBytes))")
                    } else {
                        Text("Reading…")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                Button("Stop") { model.cancel() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// A status bar as the Finder's: small secondary text. Saving and
    /// copying are menu commands; a sheet has no menu of its own, so only
    /// there do they keep a button.
    private var footer: some View {
        HStack(spacing: 10) {
            if let report = model.report {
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
            comparison
            Spacer(minLength: 0)
            if let onClose {
                Button("Save…") { model.saveReport() }
                    .disabled(model.report == nil)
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

private struct BorderedUnlessInToolbar: ViewModifier {
    let isToolbar: Bool

    func body(content: Content) -> some View {
        if isToolbar { content } else { content.textFieldStyle(.roundedBorder) }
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

/// An archive's health, entry by entry.
struct TestReportView: View {
    let report: TestReport
    let onClose: () -> Void
    @State private var showsOnlyProblems = false
    // periphery:ignore - only written through the Table binding; it is what keeps rows selectable
    @State private var selection: Set<TestReport.Row.ID> = []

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

            ForEach(report.generalProblems, id: \.self) { problem in
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }

            Table(
                showsOnlyProblems ? report.rows.filter { $0.problem != nil } : report.rows,
                selection: $selection
            ) {
                TableColumn("Status") { row in
                    Label(
                        row.problem == nil ? "Intact" : "Damaged",
                        systemImage: row.problem == nil ? "checkmark.circle.fill" : "xmark.octagon.fill"
                    )
                    .foregroundStyle(row.problem == nil ? Color.green : Color.red)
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
                    Text(row.problem ?? "").foregroundStyle(.red).lineLimit(1).help(row.problem ?? "")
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

#if DEBUG
    #Preview {
        ChecksumView(model: ChecksumModel(source: .files([URL(filePath: "/etc/hosts")])), onClose: {})
    }
#endif
