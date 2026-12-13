//
//  BrowserView.swift
//  7zzUI
//
//  The archive browser: every entry, what it is, and what it cost to store.
//

import AppKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct BrowserWindow: View {
    @State private var browser: ArchiveBrowser

    init(target: BrowserTarget, model: AppModel) {
        _browser = State(
            initialValue: ArchiveBrowser(
                url: target.url,
                preferences: model.preferences,
                queue: model.queue,
                interaction: model))
    }

    var body: some View {
        @Bindable var browser = browser

        Group {
            switch browser.phase {
            case .opening:
                ProgressView("Opening “\(browser.url.lastPathComponent)”…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let reason):
                ContentUnavailableView {
                    Label(
                        "Could not open “\(browser.url.lastPathComponent)”",
                        systemImage: "exclamationmark.triangle")
                } description: {
                    Text(reason)
                } actions: {
                    Button("Try Again") { Task { await browser.open() } }
                }
            case .ready:
                BrowserContent(browser: browser)
            }
        }
        .frame(minWidth: 640, minHeight: 360)
        .navigationTitle(browser.current?.title ?? browser.url.lastPathComponent)
        .navigationSubtitle(subtitle)
        .navigationDocument(browser.url)
        .sheet(item: $browser.passwordPrompt) { PasswordSheet(prompt: $0) }
        .alert(
            String(localized: "Could not complete the action in “\(browser.url.lastPathComponent)”"),
            isPresented: Binding(
                get: { browser.problem != nil },
                set: { if !$0 { browser.problem = nil } })
        ) {
            Button("OK", role: .cancel) { browser.problem = nil }
        } message: {
            Text(browser.problem ?? "")
        }
        .task { await browser.open() }
        .onDisappear { browser.close() }
    }

    private var subtitle: String {
        guard let level = browser.current else { return "" }
        let tree = level.tree
        var parts = [
            level.archive.formatName,
            Display.bytes(tree.totalSize),
        ]
        if let packed = tree.totalPackedSize, tree.totalSize > 0, packed > 0 {
            parts.append(String(localized: "\(Display.bytes(packed)) packed"))
        }
        return parts.joined(separator: " · ")
    }
}
