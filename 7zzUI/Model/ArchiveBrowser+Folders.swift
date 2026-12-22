//
//  ArchiveBrowser+Folders.swift
//  7zzUI
//
//  Moving around inside the open archive: folders, the stack, and
//  going up.
//

import AppKit
import Foundation
import Observation
import SevenZipKit

extension ArchiveBrowser {
    // MARK: - Folders

    /// Opens `folder` in the table, the way a double-click does in Finder.
    func enter(_ folder: ArchiveNode) {
        guard folder.isDirectory, !levels.isEmpty else { return }
        show(folder: folder.path)
    }

    /// Back to one of the folders above, or with nil to the top.
    func goToFolder(_ folder: ArchiveNode?) {
        guard !levels.isEmpty else { return }
        show(folder: folder?.path ?? "")
    }

    private func show(folder path: String) {
        let last = levels.count - 1
        let previous = levels[last].folderPath
        guard previous != path else { return }
        levels[last].folderPath = path
        // Coming back out selects the folder you were in, as Finder does.
        let target = ArchiveTree.components(of: path)
        let from = ArchiveTree.components(of: previous)
        if from.count > target.count, Array(from.prefix(target.count)) == target,
            let left = levels[last].tree.folder(at: from.prefix(target.count + 1).joined(separator: "/"))
        {
            selection = [left.id]
        } else {
            selection = []
        }
    }

    func push(_ level: Level) {
        levels.append(level)
        selection = []
        ensureCurrentLevelSorted()
        refreshMatches()
    }

    /// Pops back to `level`, at the top of it.
    func goBack(to level: Level.ID) {
        guard let position = levels.firstIndex(where: { $0.id == level }) else { return }
        if position == levels.count - 1 {
            goToFolder(nil)
            return
        }
        levels.removeSubrange((position + 1)...)
        selection = []
        ensureCurrentLevelSorted()
        refreshMatches()
    }

    /// Up one: the enclosing folder, or the archive this one is inside.
    func goUp() {
        if let folder = currentFolder {
            let parent = (folder.path as NSString).deletingLastPathComponent
            show(folder: parent)
            return
        }
        guard levels.count > 1 else { return }
        goBack(to: levels[levels.count - 2].id)
    }

    /// Where a drop, or Add Files…, puts things: into the one selected
    /// folder, or next to the one selected file, or the open folder.
    var addTarget: ArchiveNode? {
        guard selection.count == 1, let id = selection.first, let node = current?.tree.node(id)
        else { return currentFolder }
        return node
    }

    var addTargetName: String {
        guard let target = addTarget else { return String(localized: "the top of the archive") }
        let folder = target.isDirectory ? target.path : (target.path as NSString).deletingLastPathComponent
        return folder.isEmpty
            ? String(localized: "the top of the archive")
            : "“\((folder as NSString).lastPathComponent)”"
    }

    var canGoUp: Bool { currentFolder != nil || levels.count > 1 }
}
