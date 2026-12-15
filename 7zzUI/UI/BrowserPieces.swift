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
    /// A drag is over this folder row, which is where the drop would land.
    var isDropHighlighted = false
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
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(isDropHighlighted ? Color.accentColor.opacity(0.15) : Color.clear)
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
    private static var cache: [String: NSImage] = [:]

    static func icon(for node: ArchiveNode) -> NSImage {
        if node.isDirectory { return cached("/folder") { NSWorkspace.shared.icon(for: .folder) } }
        let ext = (node.name as NSString).pathExtension.lowercased()
        return cached(ext) {
            NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
        }
    }

    private static func cached(_ key: String, _ make: () -> NSImage) -> NSImage {
        if let image = cache[key] { return image }
        let image = make()
        cache[key] = image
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

struct StatusBar: View {
    let browser: ArchiveBrowser

    var body: some View {
        Group {
            if let activity = browser.activity {
                HStack(spacing: 10) {
                    ProgressView(value: activity.fractionCompleted)
                        .progressViewStyle(.linear)
                        .frame(width: 120)
                        .accessibilityLabel(activity.title)
                    Text(activity.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if activity.totalBytes > 0 {
                        Text("\(Display.bytes(activity.completedBytes)) of \(Display.bytes(activity.totalBytes))")
                            .monospacedDigit()
                    }
                    Button("Stop", systemImage: "xmark.circle.fill") { activity.cancel() }
                        .buttonStyle(.borderless)
                        .labelStyle(.iconOnly)
                    Spacer(minLength: 0)
                }
            } else {
                HStack(spacing: 10) {
                    Text(selectionLine)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .center)
                    if let level = browser.current {
                        HStack(spacing: 10) {
                            if let reason = browser.editBlockedReason, browser.levels.count == 1 {
                                Label("Read-only", systemImage: "lock.doc")
                                    .help("This archive cannot be changed: \(reason)")
                            }
                            if level.archive.hasEncryptedHeader {
                                Label("Encrypted list", systemImage: "lock")
                            }
                            if browser.levels.count > 1 {
                                (level.isInPlace ? Text("Read in place") : Text("Unpacked to a temporary file"))
                                    .help(
                                        level.isInPlace
                                            ? Text("Read straight out of the archive around it")
                                            : Text(
                                                "The archive around it compresses its contents, so this one was unpacked first"
                                            ))
                            }
                        }
                        .fixedSize()
                    }
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var selectionLine: String {
        guard let tree = browser.current?.tree else { return "" }
        if browser.selection.isEmpty {
            if browser.isShowingMatches {
                return Display.count(UInt64(browser.matches.count), .match)
            }
            return String(
                localized:
                    "\(Display.count(UInt64(tree.fileCount), .file)), \(Display.count(UInt64(tree.folderCount), .folder))"
            )
        }
        return String(localized: "\(browser.selection.count) selected — \(browser.extractionSummary)")
    }
}

/// A new name for one entry, checked as it is typed.
struct RenameSheet: View {
    let browser: ArchiveBrowser
    let node: ArchiveNode
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var problem: String?
    @FocusState private var focused: Bool

    init(browser: ArchiveBrowser, node: ArchiveNode) {
        self.browser = browser
        self.node = node
        _name = State(initialValue: node.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            (node.isDirectory ? Text("Rename Folder") : Text("Rename"))
                .font(.headline)
            if node.isDirectory, node.fileCount > 0 {
                Text("Everything inside it — \(Display.count(UInt64(node.fileCount), .file)) — moves with it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            TextField("Name", text: $name)
                .roundedTextFieldStyle()
                .focused($focused)
                .onSubmit(commit)
                .onChange(of: name, initial: true) {
                    problem = browser.validateNewName(name, for: node)
                }
            Text(problem ?? " ")
                .font(.caption)
                .foregroundStyle(.red)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Rename", action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(problem != nil || name == node.name)
            }
        }
        .padding(20)
        .frame(minWidth: 380)
        .onAppear {
            focused = true
        }
    }

    private func commit() {
        guard browser.validateNewName(name, for: node) == nil, name != node.name else { return }
        let name = name
        dismiss()
        Task { await browser.rename(node, to: name) }
    }
}
