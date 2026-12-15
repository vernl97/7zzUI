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

extension FocusedValues {
    @Entry var mainListActions: MainListActions?
}
