//
//  Chrome.swift
//  7zzUI
//
//  The few surfaces the app draws itself around its content: bars along a
//  scrolling pane, and hints that float over one while something is
//  dragged. Native components draw everything else.
//

import SwiftUI

extension View {
    /// A bar along the top or bottom of a scrolling pane: a path bar, a
    /// status line, a row of buttons that commit.
    ///
    /// On macOS 26 and later the system draws the bar and the edge effect
    /// the content scrolls under, as it does beneath the toolbar. Drawn by
    /// hand with a divider and `.bar`, the table stopped short of the bar
    /// and never passed under it, so it read as a separate panel.
    /// Earlier systems keep the hand-drawn bar and divider.
    ///
    /// `isPresent` rather than an `if` inside `content`: the fallback would
    /// still draw its divider and background around nothing. The bar is
    /// always attached and only emptied, so the pane under it keeps its
    /// identity — and its scroll position and selection — as it comes and
    /// goes.
    @ViewBuilder
    func edgeBar<Bar: View>(
        _ edge: VerticalEdge, isPresent: Bool = true,
        @ViewBuilder content: () -> Bar
    ) -> some View {
        let bar = content()
        if #available(macOS 26, *) {
            safeAreaBar(edge: edge, spacing: 0) {
                if isPresent { bar }
            }
        } else {
            safeAreaInset(edge: edge, spacing: 0) {
                if isPresent {
                    VStack(spacing: 0) {
                        if edge == .bottom { Divider() }
                        bar
                        if edge == .top { Divider() }
                    }
                    .background(.bar)
                }
            }
        }
    }

    /// Hides the window title, where the system allows it. Before macOS 15
    /// the title stays: `ToolbarDefaultItemKind.title` needs macOS 15.
    @ViewBuilder
    func hidesTitle(_ hidden: Bool) -> some View {
        if #available(macOS 15, *) {
            toolbar(removing: hidden ? .title : nil)
        } else {
            self
        }
    }

    /// The app's rounded text field: macOS 27's bordered field with a rounded
    /// border, and the older rounded border style before it.
    @ViewBuilder
    func roundedTextFieldStyle() -> some View {
        if #available(macOS 27, *) {
            textFieldStyle(.bordered)
                .textInputBorderShape(.roundedRectangle)
        } else {
            textFieldStyle(.roundedBorder)
        }
    }

    /// Hides the window toolbar's background so an empty drop surface reads
    /// as one seamless pane.
    @ViewBuilder
    func hidesToolbarBackground(_ hidden: Bool) -> some View {
        if #available(macOS 15, *) {
            toolbarBackgroundVisibility(hidden ? .hidden : .automatic, for: .windowToolbar)
        } else {
            self
        }
    }

    /// A hint floating over content while something is dragged: transient,
    /// so it is one of the few places glass belongs. Glass follows Reduce
    /// Transparency and Increase Contrast by itself.
    @ViewBuilder
    func floatingCapsule() -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular, in: .capsule)
        } else {
            background(.regularMaterial, in: Capsule())
        }
    }
}
