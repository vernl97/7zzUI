//
//  MainListActions.swift
//  7zzUI
//
//  What the Go and Edit menus can do to the main window's list.
//

import AppKit
import QuickLook
import SwiftUI

/// What the Go and Edit menus can do to the main window's list.
struct MainListActions {
    let canOpen: Bool
    let canClear: Bool
    let open: () -> Void
    let clear: () -> Void
}

/// What follows the selection: the menus' actions and the files Quick Look
/// pages through. In a modifier of its own, as `BrowserActionsModifier` is:
/// read in `MainList.body`, the selection compared every row on each click.
struct MainListSelectionModifier: ViewModifier {
    let model: AppModel
    @Binding var selection: Set<MainRow.ID>
    @Binding var previewURL: URL?
    let archives: [MainRow]
    let items: [MainRow]
    let onOpen: (Set<MainRow.ID>) -> Void

    func body(content: Content) -> some View {
        content
            // Only while the panel is up: the walk covers every gathered row.
            .quickLookPreview(
                $previewURL,
                in: previewURL == nil ? [] : MainList.files(in: selection, archives: archives, items: items)
            )
            .focusedSceneValue(
                \.mainListActions,
                MainListActions(
                    canOpen: canOpen,
                    canClear: !model.stagedArchives.isEmpty || !model.stagedItems.isEmpty,
                    open: { onOpen(selection) },
                    clear: {
                        model.clearStagedArchives()
                        model.clearStaged()
                    }
                )
            )
    }

    /// As `MainList.canOpen`, by id alone: a gathered row can always be opened.
    private var canOpen: Bool {
        selection.contains { id in
            guard case .job(let jobID) = id else { return true }
            return model.queue.job(withID: jobID)?.canOpen ?? false
        }
    }
}

extension FocusedValues {
    @Entry var mainListActions: MainListActions?
}
