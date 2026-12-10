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

private struct MainListActionsKey: FocusedValueKey {
    typealias Value = MainListActions
}

extension FocusedValues {
    var mainListActions: MainListActions? {
        get { self[MainListActionsKey.self] }
        set { self[MainListActionsKey.self] = newValue }
    }
}
