//
//  ArchiveBrowser+OpenWith.swift
//  7zzUI
//
//  Handing an entry to another app: unpack it once, then let the Finder's
//  default handler — or one picked from Open With — take over.
//

import AppKit
import Foundation
import Observation
import SevenZipKit
import UniformTypeIdentifiers

extension ArchiveBrowser {
    // MARK: - Opening elsewhere

    /// Unpacks one file and lets its default app open it.
    func openInDefaultApp(_ node: ArchiveNode) async {
        guard !node.isDirectory, let level = current else { return }
        guard let file = await extractForViewing(node, in: level) else { return }
        rememberOpenedExternally(file)
        _ = NSWorkspace.shared.open(file)
    }

    /// Unpacks one file and opens it with the app chosen in Open With.
    func open(_ node: ArchiveNode, withApplicationAt appURL: URL) async {
        guard !node.isDirectory, let level = current else { return }
        guard let file = await extractForViewing(node, in: level) else { return }
        rememberOpenedExternally(file)
        do {
            _ = try await NSWorkspace.shared.open(
                [file], withApplicationAt: appURL,
                configuration: NSWorkspace.OpenConfiguration())
        } catch {
            problem = String(
                localized: "“\(node.name)” could not be opened: \(error.localizedDescription.lowercased()).")
        }
    }

    /// Remembers a copy another app is now reading, so cache eviction never
    /// pulls the file out from under it.
    func rememberOpenedExternally(_ url: URL) {
        openedExternally.insert(url.standardizedFileURL)
    }

    /// Apps that can open `node`, most useful first: Launch Services answers
    /// for a file of the entry's type, not for the entry itself.
    ///
    /// Left synchronous on purpose: this is read from `BrowserMenu.body`, and
    /// a menu cannot await an async answer. The result is cached per
    /// extension, so only the first menu for an extension asks Launch
    /// Services; preloading it before the menu opens would need the menu's
    /// selected node, which is known only when it opens.
    func applicationsForOpening(_ node: ArchiveNode) -> [URL] {
        guard !node.isDirectory else { return [] }
        let ext = node.lowercasedFileExtension
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return [] }
        if let cached = openWithApplications[ext] { return cached }

        // A file, not just a name: Launch Services ignores a URL that is not
        // there. It is gone before the menu closes.
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let probe = scratch.appending(
            component: "open-with-\(UUID().uuidString).\(ext)", directoryHint: .notDirectory)
        guard FileManager.default.createFile(atPath: probe.path(percentEncoded: false), contents: nil)
        else { return [] }
        defer { try? FileManager.default.removeItem(at: probe) }

        var seen: Set<String> = []
        var applications = NSWorkspace.shared.urlsForApplications(toOpen: probe).filter { url in
            seen.insert(url.standardizedFileURL.path).inserted
        }
        if applications.isEmpty, let fallback = NSWorkspace.shared.urlForApplication(toOpen: type) {
            applications = [fallback]
        }
        let result = Array(applications.prefix(Self.applicationLimit))
        openWithApplications[ext] = result
        return result
    }

    /// Long enough for every app someone might want, short enough to stay a
    /// menu. Launch Services can list twenty handlers for plain text.
    static let applicationLimit = 12
}
