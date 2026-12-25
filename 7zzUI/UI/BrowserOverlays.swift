//
//  BrowserOverlays.swift
//  7zzUI
//
//  What floats over the archive browser's table: nothing found for a
//  search, and a hint while something is dragged in.
//

import SwiftUI

struct BrowserEmptySearch: View {
    var body: some View {
        ContentUnavailableView.search
    }
}

struct BrowserEmptyFilter: View {
    let browser: ArchiveBrowser

    var body: some View {
        ContentUnavailableView {
            Label("Nothing matches this filter", systemImage: "line.3.horizontal.decrease.circle")
        } actions: {
            Button("Show Everything") { browser.filter = .everything }
        }
    }
}

struct BrowserEmptyArchive: View {
    let isFolder: Bool

    var body: some View {
        ContentUnavailableView(
            "No entries", systemImage: "tray",
            description: Text(isFolder ? "This folder is empty." : "This archive is empty."))
    }
}

struct BrowserDropHint: View {
    let browser: ArchiveBrowser
    let hover: BrowserDropHover

    var body: some View {
        if hover.isTargeted {
            let canEdit = browser.canEdit
            Label(
                canEdit
                    ? String(localized: "Add to \(targetName)")
                    : String(
                        localized:
                            "Cannot change this archive: \(browser.editBlockedReason ?? String(localized: "busy"))"),
                systemImage: canEdit ? "plus.circle.fill" : "nosign"
            )
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .floatingCapsule()
            .padding(.bottom, 16)
        }
    }

    /// Where a drop would land: the folder under the pointer, or the top of
    /// the archive. Not what Add Files… would use — that goes by the
    /// selection, which a drop ignores.
    private var targetName: String {
        guard let folder = hover.target, !folder.path.isEmpty
        else { return String(localized: "the top of the archive") }
        return "“\(folder.name)”"
    }
}
