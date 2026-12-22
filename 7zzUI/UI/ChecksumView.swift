//
//  ChecksumView.swift
//  7zzUI
//
//  Checksums, one column per method, and a field to paste the one a
//  download page printed.
//

import AppKit
import SevenZipCore
import SwiftUI
import UniformTypeIdentifiers

/// A window of its own, for files on disk.
struct ChecksumWindow: View {
    @State private var model: ChecksumModel
    @State private var isDropTargeted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
            .overlay {
                if isDropTargeted {
                    dropOverlay
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isDropTargeted)
            // onDrop rather than dropDestination: the providers carry the
            // sandbox extension for a Finder drop, which a decoded URL loses.
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                Task {
                    let urls = await fileURLs(from: providers)
                    if !urls.isEmpty { model.replace(with: urls) }
                }
                return !providers.isEmpty
            }
    }

    private var dropOverlay: some View {
        ZStack(alignment: .bottom) {
            dropBorder
            Label("Drop files to compute checksums", systemImage: "number")
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .floatingCapsule()
                .padding(.bottom, 16)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    /// The drop boundary, stroked as `DropChoice` in `ContentView` is:
    /// inset by half its width, following the window's corners on
    /// macOS 26 and later.
    @ViewBuilder
    private var dropBorder: some View {
        if #available(macOS 26, *) {
            ConcentricRectangle(corners: .concentric(minimum: 12), isUniform: false)
                .stroke(Color.accentColor, lineWidth: 2)
                .padding(1)
        } else {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.accentColor, lineWidth: 2)
                .padding(1)
        }
    }
}

/// What File ▸ Save Checksums… acts on.
struct ChecksumActions {
    let canSave: Bool
    let save: () -> Void
}

extension FocusedValues {
    @Entry var checksumActions: ChecksumActions?
}

struct ChecksumView: View {
    @Bindable var model: ChecksumModel
    var onClose: (() -> Void)?
    // periphery:ignore - read and written only through the $binding the table and its observer have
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
            // Here rather than on the table: a checksum can be pasted before
            // there is one, and its match arrives together with the results.
            .background { ChecksumSelectionObserver(model: model, selection: $selection) }
            .onDisappear { model.cancel() }
    }

    private var methodsMenu: some View {
        ChecksumMethodsMenu(model: model)
    }

    private var expectedField: some View {
        ChecksumExpectedField(expected: $model.expected, isToolbar: hasToolbar)
    }

    private var footer: some View {
        ChecksumFooterView(model: model, onClose: onClose)
    }

    @ViewBuilder
    private var results: some View {
        if model.report != nil {
            ChecksumTable(model: model, selection: $selection)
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
            ChecksumProgressView(model: model)
        }
    }
}

/// Watches the compare matches in a view of its own, so a keystroke does not
/// rebuild the table's parent. New results clear the selection first.
private struct ChecksumSelectionObserver: View {
    let model: ChecksumModel
    @Binding var selection: Set<HashReport.Item.ID>

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: model.report?.items.count) { selection = [] }
            // The match is found by selecting it rather than by colouring it.
            .onChange(of: model.matches?.first?.item) { _, item in
                if let item { selection = [item] }
            }
    }
}

/// Reads the report and matches here, so typing in the compare field or a
/// progress tick only invalidates this bar.
private struct ChecksumFooterView: View {
    let model: ChecksumModel
    let onClose: (() -> Void)?

    var body: some View {
        ChecksumFooter(
            report: model.report,
            matches: model.matches,
            onClose: onClose,
            onSave: { model.saveReport() })
    }
}

/// Reads progress here, so the 15 Hz ticks only invalidate this view instead
/// of rebuilding the checksum table's parent.
private struct ChecksumProgressView: View {
    let model: ChecksumModel

    var body: some View {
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

#if DEBUG
    #Preview {
        ChecksumView(model: ChecksumModel(source: .files([URL(filePath: "/etc/hosts")])), onClose: {})
    }
#endif
