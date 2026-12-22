import SwiftUI

/// The menu actions as a scene value, in their own lightweight modifier.
/// Building them reads the selection, activity and history on every
/// arrow-key step; doing that in `BrowserContent.body` re-diffed the whole
/// window — the table and its columns included — each time. Here only this
/// modifier's body re-runs, and the content it wraps is passed through.
struct BrowserActionsModifier: ViewModifier {
    let browser: ArchiveBrowser
    @Binding var showInspector: Bool
    @Binding var showPathBar: Bool
    @Binding var showStatusBar: Bool
    let canIncreaseIconSize: Bool
    let canDecreaseIconSize: Bool
    let canResetIconSize: Bool
    let onOpenSelection: () -> Void
    let onAddFiles: () -> Void
    let onNewFolder: () -> Void
    let onRename: (ArchiveNode) -> Void
    let onIncreaseIconSize: () -> Void
    let onDecreaseIconSize: () -> Void
    let onResetIconSize: () -> Void

    func body(content: Content) -> some View {
        content.focusedSceneValue(\.browserActions, makeActions())
    }

    private func makeActions() -> BrowserActions {
        let singleNode: ArchiveNode? =
            if browser.selection.count == 1,
                let id = browser.selection.first
            {
                browser.current?.tree.node(id)
            } else {
                nil
            }
        return BrowserActions(
            canGoBack: browser.canGoBackInHistory && browser.activity == nil,
            canGoForward: browser.canGoForwardInHistory && browser.activity == nil,
            canGoUp: browser.canGoUp && browser.activity == nil,
            canOpenSelection: singleNode != nil && browser.activity == nil,
            canCopy: !browser.selection.isEmpty && browser.activity == nil,
            canEdit: browser.canEdit,
            hasSelection: !browser.selection.isEmpty,
            hasSingleSelection: singleNode != nil,
            isInspectorShown: showInspector,
            isPathBarShown: showPathBar,
            isStatusBarShown: showStatusBar,
            canIncreaseIconSize: canIncreaseIconSize,
            canDecreaseIconSize: canDecreaseIconSize,
            canResetIconSize: canResetIconSize,
            goBack: { browser.goBackInHistory() },
            goForward: { browser.goForwardInHistory() },
            goUp: { browser.goUp() },
            openSelection: { onOpenSelection() },
            copySelection: { BrowserPasteboard.copy(browser.selection, from: browser) },
            addFiles: { onAddFiles() },
            newFolder: { onNewFolder() },
            renameSelection: {
                if let singleNode { onRename(singleNode) }
            },
            deleteSelection: {
                let ids = browser.selection
                Task { await browser.delete(ids) }
            },
            copyPath: {
                guard let singleNode else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(singleNode.path, forType: .string)
            },
            toggleInspector: { showInspector.toggle() },
            togglePathBar: { showPathBar.toggle() },
            toggleStatusBar: { showStatusBar.toggle() },
            increaseIconSize: { onIncreaseIconSize() },
            decreaseIconSize: { onDecreaseIconSize() },
            resetIconSize: { onResetIconSize() }
        )
    }
}
