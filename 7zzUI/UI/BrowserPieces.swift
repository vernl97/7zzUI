//
//  BrowserPieces.swift
//  7zzUI
//
//  The small views the archive browser is built from: its cells, the
//  path and status bars, and the rename sheet.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct NameCell: View {
    let node: ArchiveNode
    let showsPath: Bool
    var iconSize: CGFloat = 16
    /// The row is renamed in place: the name becomes a field instead of text.
    var isRenaming = false
    /// Whether a drag is over this folder row, which is where the drop would land.
    let dropHover: BrowserDropHover
    var browser: ArchiveBrowser?
    var onFinishRename: (() -> Void)?

    var body: some View {
        if isRenaming, browser != nil {
            row
        } else {
            row
                .accessibilityElement(children: .combine)
                .accessibilityLabel(accessibilityLabel)
        }
    }

    private var row: some View {
        HStack(spacing: iconSize > 16 ? 8 : 6) {
            Image(nsImage: FileIcons.icon(for: node))
                .resizable()
                .interpolation(.none)
                .frame(width: iconSize, height: iconSize)
                .accessibilityHidden(true)
            if isRenaming, let browser {
                InlineRenameField(
                    browser: browser, node: node, onFinish: onFinishRename ?? {})
            } else {
                nameText
            }
            if node.isEncrypted {
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Encrypted entry")
                    .accessibilityHidden(true)
            }
            if node.isSymbolicLink {
                Image(systemName: "arrowshape.turn.up.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Symbolic link")
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, iconSize > 16 ? 2 : 0)
        .background {
            DragTag(nodeID: node.id)
        }
        .background {
            DropHighlight(nodeID: node.id, hover: dropHover)
        }
    }

    private var nameText: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(node.name)
                .lineLimit(1)
                .truncationMode(.middle)
            if showsPath, node.path != node.name {
                Text((node.path as NSString).deletingLastPathComponent)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
    }

    private var accessibilityLabel: String {
        var label = node.isDirectory ? String(localized: "Folder \(node.name)") : node.name
        if node.isEncrypted { label += String(localized: ", encrypted") }
        if node.isSymbolicLink { label += String(localized: ", symbolic link") }
        if showsPath, node.path != node.name {
            label += String(localized: ", in \((node.path as NSString).deletingLastPathComponent)")
        }
        return label
    }
}

/// On its own, so a drag redraws this and not the cell around it.
private struct DropHighlight: View {
    let nodeID: ArchiveNode.ID
    let hover: BrowserDropHover

    var body: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(hover.target?.id == nodeID ? Color.accentColor.opacity(0.15) : Color.clear)
    }
}

struct NumberCell: View {
    let text: String
    var monospaced = false

    var body: some View {
        Text(text)
            .monospacedDigit()
            .font(monospaced ? .body.monospaced() : .body)
            .foregroundStyle(.secondary)
    }
}

/// Finder icons by kind, looked up once per extension.
@MainActor
enum FileIcons {
    static let extensionLimit = 512
    private(set) static var cache: [String: NSImage] = [:]
    private static let folder = NSWorkspace.shared.icon(for: .folder)
    private static let data = NSWorkspace.shared.icon(for: .data)

    static func icon(for node: ArchiveNode) -> NSImage {
        if node.isDirectory { return folder }
        let ext = node.lowercasedFileExtension
        if ext.isEmpty { return data }
        if let image = cache[ext] { return image }
        // Not `.data` for an undeclared type too: an app may give it an icon.
        let image = UTType(filenameExtension: ext).map { NSWorkspace.shared.icon(for: $0) } ?? data
        // Starting over when full, as `DisplayDescriptionCache` does: numbered
        // parts and made-up extensions would otherwise pile up.
        if cache.count >= extensionLimit { cache.removeAll(keepingCapacity: true) }
        cache[ext] = image
        return image
    }
}

/// `outer.7z › inner.tar › docs › old`, each one a way back.
struct PathBar: View {
    let browser: ArchiveBrowser

    var body: some View {
        let trail = browser.folderTrail
        HStack(spacing: 4) {
            ForEach(Array(browser.levels.enumerated()), id: \.element.id) { position, level in
                if position > 0 { separator }
                Button {
                    browser.goBack(to: level.id)
                } label: {
                    Label(level.title, systemImage: position == 0 ? "archivebox" : "shippingbox")
                        .lineLimit(1)
                }
                .buttonStyle(.borderless)
                .disabled((position == browser.levels.count - 1 && trail.isEmpty) || browser.activity != nil)
            }
            ForEach(Array(trail.enumerated()), id: \.element.id) { position, folder in
                separator
                Button {
                    browser.goToFolder(folder)
                } label: {
                    Label(folder.name, systemImage: "folder")
                        .lineLimit(1)
                }
                .buttonStyle(.borderless)
                .disabled(position == trail.count - 1 || browser.activity != nil)
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var separator: some View {
        Image(systemName: "chevron.right")
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }
}
