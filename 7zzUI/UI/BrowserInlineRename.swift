//
//  BrowserInlineRename.swift
//  7zzUI
//
//  Renaming a row where it sits, the way the Finder does: a field in the
//  name cell, Return to keep the name, Esc to leave it alone.
//

import AppKit
import SwiftUI

/// The name cell's editor. It owns only the draft: the browser still
/// validates and writes, so inline and sheet renaming share one rule.
struct InlineRenameField: View {
    let browser: ArchiveBrowser
    let node: ArchiveNode
    var onFinish: () -> Void = {}

    @State private var name: String
    @State private var isFinished = false
    @FocusState private var isFocused: Bool

    init(browser: ArchiveBrowser, node: ArchiveNode, onFinish: @escaping () -> Void = {}) {
        self.browser = browser
        self.node = node
        self.onFinish = onFinish
        _name = State(initialValue: node.name)
    }

    var body: some View {
        TextField("Name", text: $name)
            .textFieldStyle(.plain)
            .font(.body)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 1)
            }
            .frame(maxWidth: 240)
            .focused($isFocused)
            .task { isFocused = true }
            .onSubmit(commit)
            .onExitCommand(perform: cancel)
            .onChange(of: isFocused) { _, focused in
                // Clicking away is a decision too: keep a valid new name,
                // drop anything that would have been refused.
                guard !focused, !isFinished else { return }
                if browser.validateNewName(name, for: node) == nil {
                    commit()
                } else {
                    cancel()
                }
            }
    }

    /// Return: the same check the rename sheet makes, then the browser's
    /// one write path. An invalid name keeps the field up to be corrected.
    private func commit() {
        guard !isFinished else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard browser.validateNewName(trimmed, for: node) == nil else {
            NSSound.beep()
            return
        }
        isFinished = true
        onFinish()
        guard trimmed != node.name else { return }
        Task { await browser.rename(node, to: trimmed) }
    }

    private func cancel() {
        guard !isFinished else { return }
        isFinished = true
        onFinish()
    }
}
