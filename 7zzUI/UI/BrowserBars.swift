//
//  BrowserBars.swift
//  7zzUI
//
//  The path and status bars along the bottom of the archive browser:
//  bars the table scrolls under, not panes stacked beside it.
//

import SwiftUI

struct BrowserBars: View {
    let browser: ArchiveBrowser
    let showPathBar: Bool
    let showStatusBar: Bool

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            if showPathBar {
                PathBar(browser: browser)
            }
            if showPathBar && showStatusBar {
                Divider()
            }
            if showStatusBar {
                StatusBar(browser: browser)
            }
        }
        .background(.bar)
    }
}
