//
//  ArchiveBrowser+DraggingOut.swift
//  7zzUI
//
//  What a drag to the Finder hands over: a copy in the scratch
//  folder.
//

import AppKit
import Foundation
import Observation
import SevenZipKit

extension ArchiveBrowser {
    // MARK: - Dragging out

    /// What a drag to the Finder hands over for `node`: a copy in the scratch
    /// folder, the same one a preview would use. The drag carries a file
    /// promise, and this runs only once the drop has landed somewhere.
    ///
    /// `level` is the one the drag started from. If the archive has changed
    /// since — an edit reopens it — the node is gone and so is the promise.
    /// Drags wait for each other and for edits: each has one activity to
    /// show, and an edit swaps the file a drag would read.
    func fileForDrag(_ node: ArchiveNode, from level: Level.ID) async -> URL? {
        await serialized {
            guard !self.isClosing else { return nil }
            guard let level = self.levels.first(where: { $0.id == level }),
                level.tree.node(node.id) === node
            else {
                self.problem = String(
                    localized: "“\(node.name)” is no longer where it was: the archive has changed since the drag began."
                )
                return nil
            }
            return await self.extractForViewing(node, in: level)
        }
    }
}
