//
//  BrowserContent+Panels.swift
//  7zzUI
//
//  The system panels the browser opens: Add Files… and Extract…. They live
//  apart from the window's own state so `BrowserContent` stays a readable
//  wiring list.
//

import AppKit
import SwiftUI

extension BrowserContent {
    /// Asks for files to add, and where they go: the folder a drop would use.
    func chooseFilesToAdd(to target: ArchiveNode?, named targetName: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Add to \(targetName) in “\(browser.current?.title ?? "")”:")
        panel.prompt = String(localized: "Add")
        let onlyOlder = NSButton(
            checkboxWithTitle: String(localized: "Only replace entries older than the file"),
            target: nil, action: nil)
        onlyOlder.state = browser.preferences.onlyReplaceOlder ? .on : .off
        panel.accessoryView = onlyOlder
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        browser.preferences.onlyReplaceOlder = onlyOlder.state == .on
        Task { await browser.add(panel.urls, into: target) }
    }

    /// Asks where the selection should be unpacked, then extracts it there.
    func chooseDestinationAndExtract() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = browser.defaultDestination
        panel.message = String(localized: "Extract \(browser.extractionSummary.lowercasedFirst) into:")
        panel.prompt = String(localized: "Extract")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        // Not one after the other: the panel already gave us the folder for
        // now, and what is selected may change while the grant is recorded.
        Task { await FolderAccess.shared.grant(folder) }
        Task { await browser.extract(to: folder) }
    }
}

extension String {
    fileprivate var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
