//
//  NoZoom.swift
//  7zzUI
//
//  Turns off the window's full screen and zoom button.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Turns off the window's full screen and zoom. SwiftUI's
/// `windowFullScreenBehavior(.disabled)` needs macOS 15, and its
/// content-size resizability leaves the green button live because the
/// height still follows the rows. `rowCount` is only there so the button is
/// put back to grey after a row comes or goes, should SwiftUI re-enable it
/// when it resizes the window.
struct NoZoom: NSViewRepresentable {
    // periphery:ignore - never read on purpose; see above
    let rowCount: Int

    func makeNSView(context: Context) -> NSView { Probe() }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? Probe)?.apply()
    }

    private final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            guard let window else { return }
            window.collectionBehavior.remove(.fullScreenPrimary)
            window.collectionBehavior.insert(.fullScreenNone)
            window.standardWindowButton(.zoomButton)?.isEnabled = false
        }
    }
}
