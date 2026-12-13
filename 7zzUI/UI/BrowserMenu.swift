//
//  BrowserMenu.swift
//  7zzUI
//
//  The context menu for the selected entries in the archive browser.
//

import AppKit
import SwiftUI

struct BrowserMenu: View {
    let browser: ArchiveBrowser
    let ids: Set<ArchiveNode.ID>
    @Binding var renaming: ArchiveNode?
    let onExtract: () -> Void
    let onAddFiles: () -> Void

    var body: some View {
        let nodes = ids.compactMap { browser.current?.tree.node($0) }
        if nodes.count == 1, let node = nodes.first, !node.isDirectory {
            Button("Open", systemImage: "arrow.up.forward.app") {
                Task { await browser.openInDefaultApp(node) }
            }
            let applications = browser.applicationsForOpening(node)
            if !applications.isEmpty {
                Menu("Open With", systemImage: "app.badge") {
                    ForEach(applications, id: \.self) { application in
                        Button(FileManager.default.displayName(atPath: application.path(percentEncoded: false))) {
                            Task { await browser.open(node, withApplicationAt: application) }
                        }
                    }
                }
            }
            Button("Quick Look", systemImage: "eye") { Task { await browser.preview(node) } }
            Button("Open as Archive", systemImage: "shippingbox") { Task { await browser.descend(into: node) } }
            Divider()
        }
        if !nodes.isEmpty {
            Button("Copy", systemImage: "doc.on.doc") {
                BrowserPasteboard.copy(ids, from: browser)
            }
            Button("Extract…", systemImage: "arrow.down.document") {
                browser.selection = ids
                onExtract()
            }
            Button("Extract Here", systemImage: "arrow.down.to.line") {
                browser.selection = ids
                Task { await browser.extract(to: browser.defaultDestination) }
            }
        }
        if browser.editBlockedReason == nil {
            Divider()
            if nodes.count == 1, let node = nodes.first {
                Button("Rename…", systemImage: "pencil") { renaming = node }
                    .disabled(!browser.canEdit)
            }
            if !nodes.isEmpty {
                Button("Delete", systemImage: "trash") { Task { await browser.delete(ids) } }
                    .disabled(!browser.canEdit)
            }
            Button("Add Files…", systemImage: "plus") {
                browser.selection = ids
                onAddFiles()
            }
            .disabled(!browser.canEdit)
        }
        if nodes.count == 1, let node = nodes.first {
            Divider()
            Button("Copy Path", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(node.path, forType: .string)
            }
        }
    }
}
