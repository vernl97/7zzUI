//
//  BrowserOverlays.swift
//  7zzUI
//
//  What floats over the archive browser's table: nothing found for a
//  search, and a hint while something is dragged in.
//

import SwiftUI

struct BrowserEmptySearch: View {
    let searchText: String

    var body: some View {
        ContentUnavailableView.search(text: searchText)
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
    let canEdit: Bool
    let addTargetName: String
    let editBlockedReason: String?

    var body: some View {
        Label(
            canEdit
                ? String(localized: "Add to \(addTargetName)")
                : String(
                    localized:
                        "Cannot change this archive: \(editBlockedReason ?? String(localized: "busy"))"),
            systemImage: canEdit ? "plus.circle.fill" : "nosign"
        )
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .floatingCapsule()
        .padding(.bottom, 16)
    }
}
