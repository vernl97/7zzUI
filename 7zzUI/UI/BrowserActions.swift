//
//  BrowserActions.swift
//  7zzUI
//
//  What the menus can do to the archive browser window.
//

import AppKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct BrowserActions {
    let canGoBack: Bool
    let canGoForward: Bool
    let canGoUp: Bool
    let canOpenSelection: Bool
    let canQuickLook: Bool
    let canEdit: Bool
    let hasSelection: Bool
    let hasSingleSelection: Bool
    let isBusy: Bool
    let isInspectorShown: Bool
    let isPathBarShown: Bool
    let isStatusBarShown: Bool
    let canIncreaseIconSize: Bool
    let canDecreaseIconSize: Bool
    let canResetIconSize: Bool

    let goBack: () -> Void
    let goForward: () -> Void
    let goUp: () -> Void
    let openSelection: () -> Void
    let quickLook: () -> Void
    let extract: () -> Void
    let addFiles: () -> Void
    let renameSelection: () -> Void
    let deleteSelection: () -> Void
    let copyPath: () -> Void
    let test: () -> Void
    let checksums: () -> Void
    let toggleInspector: () -> Void
    let togglePathBar: () -> Void
    let toggleStatusBar: () -> Void
    let increaseIconSize: () -> Void
    let decreaseIconSize: () -> Void
    let resetIconSize: () -> Void
}

private struct BrowserActionsKey: FocusedValueKey {
    typealias Value = BrowserActions
}

extension FocusedValues {
    var browserActions: BrowserActions? {
        get { self[BrowserActionsKey.self] }
        set { self[BrowserActionsKey.self] = newValue }
    }
}
