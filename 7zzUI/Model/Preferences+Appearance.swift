//
//  Preferences+Appearance.swift
//  7zzUI
//
//  Window appearance driven by the stored preference.
//

import AppKit

extension Preferences {
    /// Sets every window's appearance. `nil` follows the system.
    func applyAppearance() {
        guard let app = NSApp else { return }
        switch appearance {
        case .system: app.appearance = nil
        case .light: app.appearance = NSAppearance(named: .aqua)
        case .dark: app.appearance = NSAppearance(named: .darkAqua)
        }
    }
}
