//
//  BrowserToolbar.swift
//  7zzUI
//
//  The archive browser window's toolbar: navigation and filtering up
//  front, extraction as the primary action, and the rest customizable.
//

import Foundation
import SevenZipCore
import SwiftUI

struct BrowserToolbar: CustomizableToolbarContent {
    @Bindable var browser: ArchiveBrowser
    @Binding var showInspector: Bool
    let onExtract: () -> Void
    let onAddFiles: () -> Void

    @ToolbarContentBuilder
    var body: some CustomizableToolbarContent {
        ToolbarItem(id: "navigation", placement: .navigation) {
            ControlGroup {
                Button("Back", systemImage: "chevron.left") { browser.goBackInHistory() }
                    .disabled(!browser.canGoBackInHistory || browser.activity != nil)
                    .help("See the previous location")
                Button("Forward", systemImage: "chevron.right") { browser.goForwardInHistory() }
                    .disabled(!browser.canGoForwardInHistory || browser.activity != nil)
                    .help("See the next location")
            } label: {
                Label("Back/Forward", systemImage: "chevron.left.chevron.right")
            }
            .controlGroupStyle(.navigation)
        }
        ToolbarItem(id: "filter") {
            Menu {
                Picker("Show", selection: $browser.filter) {
                    ForEach(EntryFilter.allCases) { filter in
                        Label(filter.title, systemImage: filter.systemImage).tag(filter)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                if browser.filter == .everything {
                    Label("Filter", systemImage: EntryFilter.everything.systemImage)
                        .labelStyle(.iconOnly)
                } else {
                    Label(browser.filter.title, systemImage: browser.filter.systemImage)
                        .labelStyle(.titleAndIcon)
                }
            }
            .help("Show only one kind of file")
        }
        ToolbarItem(id: "extract", placement: .primaryAction) {
            Button("Extract…", systemImage: "arrow.down.document") {
                onExtract()
            }
            .accessibilityIdentifier(AccessibilityID.Browser.extractButton)
            .help(browser.extractionSummary)
        }
        ToolbarItem(id: "more") {
            Menu {
                Button("Quick Look", systemImage: "eye") {
                    if let node = browser.previewableSelection { Task { await browser.preview(node) } }
                }
                .disabled(browser.previewableSelection == nil || browser.activity != nil)

                if browser.editBlockedReason == nil {
                    Divider()
                    Button("Add Files…", systemImage: "plus") { onAddFiles() }
                        .disabled(!browser.canEdit)
                    Button("Delete", systemImage: "trash") {
                        let ids = browser.selection
                        Task { await browser.delete(ids) }
                    }
                    .disabled(!browser.canEdit || browser.selection.isEmpty)
                }

                Divider()
                Button("Test", systemImage: "checkmark.shield") { Task { await browser.test() } }
                Button("Checksums", systemImage: "number") { Task { await browser.showChecksums() } }
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .disabled(browser.activity != nil)
            .help("More actions for this archive")
        }
        ToolbarItem(id: "inspector") {
            Button("Inspector", systemImage: "sidebar.trailing") {
                showInspector.toggle()
            }
            .accessibilityIdentifier(AccessibilityID.Browser.inspectorToggle)
            .help("Show or hide the Inspector")
        }
        optionalItems
    }

    @ToolbarContentBuilder
    private var optionalItems: some CustomizableToolbarContent {
        ToolbarItem(id: "quicklook", showsByDefault: false) {
            Button("Quick Look", systemImage: "eye") {
                if let node = browser.previewableSelection { Task { await browser.preview(node) } }
            }
            .disabled(browser.previewableSelection == nil || browser.activity != nil)
            .help("Preview the selected file")
        }
        ToolbarItem(id: "add", showsByDefault: false) {
            AddFilesToolbarButton(browser: browser, onAddFiles: onAddFiles)
        }
        ToolbarItem(id: "delete", showsByDefault: false) {
            Button("Delete", systemImage: "trash") {
                let ids = browser.selection
                Task { await browser.delete(ids) }
            }
            .disabled(!browser.canEdit || browser.selection.isEmpty)
            .help("Remove the selected items from the archive")
        }
        ToolbarItem(id: "test", showsByDefault: false) {
            Button("Test", systemImage: "checkmark.shield") { Task { await browser.test() } }
                .disabled(browser.activity != nil)
                .help(
                    browser.selection.isEmpty
                        ? Text("Check every entry decodes intact")
                        : Text("Check the selected entries decode intact"))
        }
        ToolbarItem(id: "checksums", showsByDefault: false) {
            Button("Checksums", systemImage: "number") { Task { await browser.showChecksums() } }
                .disabled(browser.activity != nil)
                .help("Checksums of the selected entries, or all of them")
        }
    }
}

/// The optional Add Files item, in its own view so reading the selection for
/// its help text does not invalidate `BrowserContent.body`.
private struct AddFilesToolbarButton: View {
    let browser: ArchiveBrowser
    let onAddFiles: () -> Void

    var body: some View {
        Button("Add Files…", systemImage: "plus") { onAddFiles() }
            .disabled(!browser.canEdit)
            .help(
                browser.editBlockedReason.map { String(localized: "Cannot change this archive: \($0)") }
                    ?? String(localized: "Add files to \(addTargetName)"))
    }

    private var addTargetName: String {
        guard browser.selection.count == 1, let id = browser.selection.first,
            let node = browser.current?.tree.node(id)
        else { return String(localized: "the top of the archive") }
        let folder = node.isDirectory ? node.path : (node.path as NSString).deletingLastPathComponent
        return folder.isEmpty
            ? String(localized: "the top of the archive")
            : "“\((folder as NSString).lastPathComponent)”"
    }
}
