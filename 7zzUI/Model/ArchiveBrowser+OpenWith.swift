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

    /// Apps that can open `node`, most useful first.
    func applicationsForOpening(_ node: ArchiveNode) -> [URL] {
        guard !node.isDirectory else { return [] }
        return OpenWithApplications.forExtension(node.lowercasedFileExtension)
    }
}

/// Launch Services' answers per file extension, shared by every window.
///
/// Left synchronous on purpose: this is read from `BrowserMenu.body`, and a
/// menu cannot await an async answer. Asked by type rather than about a file
/// of that type: the apps are the same, and nothing is written to disk.
@MainActor
enum OpenWithApplications {
    /// Long enough for every app someone might want, short enough to stay a
    /// menu. Launch Services can list twenty handlers for plain text.
    static let applicationLimit = 12
    static let extensionLimit = 256
    private(set) static var cache: [String: [URL]] = [:]

    static func forExtension(_ ext: String) -> [URL] {
        if let cached = cache[ext] { return cached }
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return [] }
        var seen: Set<String> = []
        var applications = NSWorkspace.shared.urlsForApplications(toOpen: type).filter { url in
            seen.insert(url.standardizedFileURL.path).inserted
        }
        if applications.isEmpty, let fallback = NSWorkspace.shared.urlForApplication(toOpen: type) {
            applications = [fallback]
        }
        let result = Array(applications.prefix(applicationLimit))
        if cache.count >= extensionLimit { cache.removeAll(keepingCapacity: true) }
        cache[ext] = result
        return result
    }

    /// An app installed or removed meanwhile: that takes leaving this one.
    static func forget() {
        cache.removeAll(keepingCapacity: true)
    }
}
