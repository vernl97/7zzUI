//
//  ArchiveBrowser+NewFolder.swift
//  7zzUI
//
//  Making a folder inside the archive. An archive holds paths, not folders,
//  so a new folder is a temporary empty directory on disk added through the
//  same write path as any other addition — then reopened and selected.
//

import AppKit
import Foundation
import Observation
import SevenZipKit

extension ArchiveBrowser {
    // MARK: - New Folder

    /// Adds an empty folder, named the way the Finder names one, to `target`
    /// (or the open folder), selects it and returns the node the reopened
    /// tree gave it. `nil` when the archive did not take it.
    @discardableResult
    func createFolder(in target: ArchiveNode?) async -> ArchiveNode? {
        guard let level = current else { return nil }
        let folderPath =
            target.map {
                $0.isDirectory ? $0.path : ($0.path as NSString).deletingLastPathComponent
            } ?? currentFolder?.path ?? ""
        let name = uniqueFolderName(in: folderPath, tree: level.tree)
        let path = folderPath.isEmpty ? name : "\(folderPath)/\(name)"

        // A unique container keeps two windows making an "untitled folder"
        // at the same time from deleting each other's directory.
        let container = FileManager.default.temporaryDirectory.appending(
            component: "7zzUI-\(UUID().uuidString)", directoryHint: .isDirectory)
        let tempFolder = container.appending(component: name, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(
                at: tempFolder, withIntermediateDirectories: true)
        } catch {
            problem = String(
                localized:
                    "A new folder could not be created: \(error.localizedDescription.lowercased())"
            )
            return nil
        }
        defer { try? FileManager.default.removeItem(at: container) }

        await add([tempFolder], into: target ?? currentFolder)
        guard let node = current?.tree.folder(at: path) else { return nil }
        selection = [node.id]
        return node
    }

    /// The first free "untitled folder", "untitled folder 2", … among the
    /// folder's siblings. Compared case-insensitively, as the Finder does.
    private func uniqueFolderName(in folderPath: String, tree: ArchiveTree) -> String {
        let siblings = tree.folder(at: folderPath)?.children ?? tree.roots
        var candidate = String(localized: "untitled folder")
        var number = 2
        while siblings.contains(where: { $0.name.caseInsensitiveCompare(candidate) == .orderedSame }) {
            candidate = String(localized: "untitled folder \(number)")
            number += 1
        }
        return candidate
    }
}
