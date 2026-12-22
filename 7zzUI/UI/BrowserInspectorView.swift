//
//  BrowserInspectorView.swift
//  7zzUI
//
//  Finder-style inspector pane for the archive browser: preview icon, quick
//  actions, and compression or integrity details for the current selection.
//

import AppKit
import SevenZipCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct BrowserInspectorView: View {
    let browser: ArchiveBrowser
    let onExtract: () -> Void

    // Memoised `NSWorkspace` archive icon. Activity/progress redraws must
    // not re-ask Launch Services for it; it is refreshed only when the
    // level or URL it was computed for actually changes (see
    // `refreshInspectorCache()`). The selection summary lives on the
    // browser, already cached for every selection and levels change.
    @State private var archiveIcon: NSImage?
    @State private var archiveIconLevelID: ArchiveBrowser.Level.ID?
    @State private var archiveIconURL: URL?
    @State private var archiveIconLevelCount = -1
    @State private var archiveIconTitle = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let level = browser.current {
                    if browser.selection.count == 1,
                        let id = browser.selection.first,
                        let node = level.tree.node(id)
                    {
                        singleNodeView(node, in: level)
                    } else if browser.selection.count > 1 {
                        multiSelectionView
                    } else {
                        archiveView(level)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { refreshInspectorCache() }
        .onChange(of: browser.selection) { _, _ in refreshInspectorCache() }
        .onChange(of: browser.current?.id) { _, _ in refreshInspectorCache() }
        .onChange(of: browser.url) { _, _ in refreshInspectorCache() }
    }

    /// Recomputes the memoised icon, but only when the level or URL it
    /// belongs to has changed.
    private func refreshInspectorCache() {
        if let level = browser.current,
            archiveIcon == nil
                || archiveIconLevelID != level.id
                || archiveIconURL != browser.url
                || archiveIconLevelCount != browser.levels.count
                || archiveIconTitle != level.title
        {
            archiveIcon = makeArchiveIcon(for: level)
            archiveIconLevelID = level.id
            archiveIconURL = browser.url
            archiveIconLevelCount = browser.levels.count
            archiveIconTitle = level.title
        }
    }

    /// The memoised archive icon, computed fresh only on the render where
    /// the level or URL first changes, before `refreshInspectorCache()`
    /// stores it; unrelated redraws reuse the stored image.
    private func memoizedArchiveIcon(for level: ArchiveBrowser.Level) -> NSImage {
        if archiveIconLevelID == level.id,
            archiveIconURL == browser.url,
            archiveIconLevelCount == browser.levels.count,
            archiveIconTitle == level.title,
            let archiveIcon
        {
            return archiveIcon
        }
        return makeArchiveIcon(for: level)
    }

    @ViewBuilder
    private func singleNodeView(_ node: ArchiveNode, in level: ArchiveBrowser.Level) -> some View {
        VStack(spacing: 8) {
            Image(nsImage: FileIcons.icon(for: node))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 64, height: 64)
            Text(node.name)
                .font(.headline)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            Text(node.kindDescription)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)

        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                if !node.isDirectory {
                    openButton(node)
                    quickLookButton(node)
                }
                extractButton
            }
            VStack(alignment: .leading, spacing: 8) {
                if !node.isDirectory {
                    openButton(node)
                    quickLookButton(node)
                }
                extractButton
            }
        }
        .controlSize(.small)

        Divider()

        VStack(alignment: .leading, spacing: 8) {
            InspectorRow(label: "Location", value: locationDescription(for: node, in: level))
            if node.isDirectory {
                InspectorRow(label: "Items", value: Display.count(UInt64(node.fileCount), .file))
            }
            InspectorRow(label: "Size", value: node.size.map(Display.bytes) ?? "--")
            InspectorRow(label: "Packed", value: node.packedSize.map(Display.bytes) ?? "--")
            InspectorRow(label: "Ratio", value: node.ratioDescription.isEmpty ? "--" : node.ratioDescription)
            InspectorRow(label: "Method", value: node.method.isEmpty ? "--" : node.method)
            InspectorRow(
                label: "Modified", value: node.modified?.formatted(date: .abbreviated, time: .shortened) ?? "--")
            if !node.checksumDescription.isEmpty {
                InspectorRow(label: "CRC-32", value: node.checksumDescription, monospaced: true)
            }
            if !node.permissionsDescription.isEmpty {
                InspectorRow(label: "Permissions", value: node.permissionsDescription, monospaced: true)
            }
            if node.isEncrypted {
                InspectorRow(label: "Encryption", value: String(localized: "Encrypted"))
            }
            if node.isSymbolicLink {
                InspectorRow(label: "Link", value: String(localized: "Symbolic link"))
            }
        }
    }

    private func openButton(_ node: ArchiveNode) -> some View {
        Button("Open", systemImage: "arrow.up.forward.app") {
            Task { await browser.openInDefaultApp(node) }
        }
        .frame(maxWidth: .infinity)
    }

    private func quickLookButton(_ node: ArchiveNode) -> some View {
        Button("Quick Look", systemImage: "eye") {
            Task { await browser.preview(node) }
        }
        .disabled(browser.activity != nil)
        .frame(maxWidth: .infinity)
    }

    private var extractButton: some View {
        Button("Extract…", systemImage: "arrow.down.document", action: onExtract)
            .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var multiSelectionView: some View {
        let summary = browser.selectionSummary
        VStack(spacing: 8) {
            Image(systemName: "doc.on.doc")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.secondary)
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            Text("\(browser.selection.count) selected")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("\(Display.count(UInt64(summary.files), .file)) · \(Display.bytes(summary.bytes))")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)

        Button("Extract…", systemImage: "arrow.down.document", action: onExtract)
            .controlSize(.small)
            .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func archiveView(_ level: ArchiveBrowser.Level) -> some View {
        let tree = level.tree
        VStack(spacing: 8) {
            Image(nsImage: memoizedArchiveIcon(for: level))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 64, height: 64)
            Text(level.title)
                .font(.headline)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            Text(level.archive.formatName)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)

        Button("Extract…", systemImage: "arrow.down.document", action: onExtract)
            .controlSize(.small)
            .frame(maxWidth: .infinity)

        Divider()

        VStack(alignment: .leading, spacing: 8) {
            InspectorRow(label: "Format", value: level.archive.formatName)
            InspectorRow(
                label: "Items",
                value: String(
                    localized:
                        "\(Display.count(UInt64(tree.fileCount), .file)), \(Display.count(UInt64(tree.folderCount), .folder))"
                )
            )
            InspectorRow(label: "Uncompressed", value: Display.bytes(tree.totalSize))
            if let packed = tree.totalPackedSize, packed > 0 {
                InspectorRow(label: "Compressed", value: Display.bytes(packed))
                if tree.totalSize > 0 {
                    let ratio = (Double(packed) / Double(tree.totalSize))
                        .formatted(.percent.precision(.fractionLength(0)))
                    InspectorRow(label: "Ratio", value: ratio)
                }
            }
            if level.archive.hasEncryptedHeader {
                InspectorRow(label: "Header", value: String(localized: "Encrypted list"))
            }
            if let reason = browser.editBlockedReason {
                InspectorRow(label: "Access", value: String(localized: "Read-only (\(reason))"))
            }
        }
    }

    private func locationDescription(for node: ArchiveNode, in level: ArchiveBrowser.Level) -> String {
        let parent = (node.path as NSString).deletingLastPathComponent
        return parent.isEmpty ? level.title : parent
    }

    private func makeArchiveIcon(for level: ArchiveBrowser.Level) -> NSImage {
        if browser.levels.count == 1 {
            return NSWorkspace.shared.icon(forFile: browser.url.path(percentEncoded: false))
        }
        let ext = (level.title as NSString).pathExtension.lowercased()
        return NSWorkspace.shared.icon(for: .init(filenameExtension: ext) ?? .archive)
    }
}

private struct InspectorRow: View {
    let label: LocalizedStringKey
    let value: String
    var monospaced = false

    var body: some View {
        LabeledContent(label) {
            Text(value)
                .font(monospaced ? .callout.monospaced() : .callout)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}
