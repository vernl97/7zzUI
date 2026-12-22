import SevenZipCore
import SwiftUI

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
            if browser.isShowingMatches, !(browser.matches.isEmpty && browser.isSearching) {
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
