//
//  AppModel+Panels.swift
//  7zzUI
//
//  The open panels behind the toolbar and menu commands: each picks
//  items and hands them to the same entry points a drop uses.
//

import AppKit

extension AppModel {
    func chooseArchivesToExtract() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose archives to extract.")
        panel.prompt = String(localized: "Extract")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        // Explicit choice, so no extension filter: if the engine can open it,
        // it gets extracted.
        extract(panel.urls)
    }

    func chooseArchivesToBrowse() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose archives to look inside.")
        panel.prompt = String(localized: "Open")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        browse(panel.urls)
    }

    func chooseArchivesToTest() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = String(
            localized: "Choose archives to test. Nothing is written: every entry is decoded and checked.")
        panel.prompt = String(localized: "Test")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        test(panel.urls)
    }

    func chooseItemsForChecksums() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose files or folders to checksum.")
        panel.prompt = String(localized: "Checksum")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        show(.checksums(ChecksumTarget(urls: panel.urls)))
    }

    func chooseItemsToCompress() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose files and folders to compress.")
        panel.prompt = String(localized: "Choose")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let urls = panel.urls
        Task { await beginCompression(of: urls) }
    }

    /// The main window's right target, clicked rather than dropped on.
    func chooseItemsToStage() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose files and folders to add to the archive.")
        panel.prompt = String(localized: "Add")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        stage(panel.urls)
    }

    /// The main window's left target, clicked rather than dropped on.
    func chooseArchivesToStage() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose archives to extract.")
        panel.prompt = String(localized: "Add")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        // Explicit choice, so no extension filter, as for the toolbar.
        stageArchives(panel.urls)
    }
}
