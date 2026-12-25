//
//  BrowserToolbar.swift
//  7zzUI
//
//  The archive browser window's toolbar: navigation and filtering up
//  front, extraction as the primary action, and the rest customizable.
//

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
            HistoryToolbarButtons(browser: browser)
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
            ExtractToolbarButton(browser: browser, onExtract: onExtract)
        }
        ToolbarItem(id: "more") {
            MoreToolbarMenu(browser: browser, onAddFiles: onAddFiles)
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
            QuickLookToolbarButton(browser: browser)
                .help("Preview the selected file")
        }
        ToolbarItem(id: "add", showsByDefault: false) {
            AddFilesToolbarButton(browser: browser, onAddFiles: onAddFiles)
        }
        ToolbarItem(id: "delete", showsByDefault: false) {
            DeleteToolbarButton(browser: browser)
                .help("Remove the selected items from the archive")
        }
        ToolbarItem(id: "test", showsByDefault: false) {
            TestToolbarButton(browser: browser)
        }
        ToolbarItem(id: "checksums", showsByDefault: false) {
            ChecksumsToolbarButton(browser: browser)
        }
    }
}

// Every item that reads the selection or the running activity is a view of its
// own: read in `BrowserToolbar.body`, they invalidate `BrowserContent.body`,
// and each arrow-key step then compares every row of the table again.

private struct HistoryToolbarButtons: View {
    let browser: ArchiveBrowser

    var body: some View {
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
}

private struct ExtractToolbarButton: View {
    let browser: ArchiveBrowser
    let onExtract: () -> Void

    var body: some View {
        Button("Extract…", systemImage: "arrow.down.document") { onExtract() }
            .accessibilityIdentifier(AccessibilityID.Browser.extractButton)
            .help(browser.extractionSummary)
    }
}

private struct MoreToolbarMenu: View {
    let browser: ArchiveBrowser
    let onAddFiles: () -> Void

    var body: some View {
        Menu {
            QuickLookToolbarButton(browser: browser)

            if browser.editBlockedReason == nil {
                Divider()
                Button("Add Files…", systemImage: "plus") { onAddFiles() }
                    .disabled(!browser.canEdit)
                DeleteToolbarButton(browser: browser)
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
}

private struct QuickLookToolbarButton: View {
    let browser: ArchiveBrowser

    var body: some View {
        Button("Quick Look", systemImage: "eye") {
            if let node = browser.previewableSelection { Task { await browser.preview(node) } }
        }
        .disabled(browser.previewableSelection == nil || browser.activity != nil)
    }
}

private struct DeleteToolbarButton: View {
    let browser: ArchiveBrowser

    var body: some View {
        Button("Delete", systemImage: "trash") {
            let ids = browser.selection
            Task { await browser.delete(ids) }
        }
        .disabled(!browser.canEdit || browser.selection.isEmpty)
    }
}

private struct TestToolbarButton: View {
    let browser: ArchiveBrowser

    var body: some View {
        Button("Test", systemImage: "checkmark.shield") { Task { await browser.test() } }
            .disabled(browser.activity != nil)
            .help(
                browser.selection.isEmpty
                    ? Text("Check every entry decodes intact")
                    : Text("Check the selected entries decode intact"))
    }
}

private struct ChecksumsToolbarButton: View {
    let browser: ArchiveBrowser

    var body: some View {
        Button("Checksums", systemImage: "number") { Task { await browser.showChecksums() } }
            .disabled(browser.activity != nil)
            .help("Checksums of the selected entries, or all of them")
    }
}

private struct AddFilesToolbarButton: View {
    let browser: ArchiveBrowser
    let onAddFiles: () -> Void

    var body: some View {
        Button("Add Files…", systemImage: "plus") { onAddFiles() }
            .disabled(!browser.canEdit)
            .help(
                browser.editBlockedReason.map { String(localized: "Cannot change this archive: \($0)") }
                    ?? String(localized: "Add files to \(browser.addTargetName)"))
    }
}
