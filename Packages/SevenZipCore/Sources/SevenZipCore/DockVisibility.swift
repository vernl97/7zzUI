//
//  DockVisibility.swift
//  SevenZipCore
//
//  When the app shows its Dock icon.
//

import Foundation

/// When the app shows its Dock icon.
public nonisolated enum DockVisibility: String, CaseIterable, Identifiable, Sendable {
    case always
    case whenConfigurationWindowsOpen
    case never

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .always: String(localized: "Always")
        case .whenConfigurationWindowsOpen:
            String(localized: "Only if configuration windows are open")
        case .never: String(localized: "Never")
        }
    }

    /// Whether the Dock icon should be shown with this many configuration windows open.
    public func showsDockIcon(configurationWindowCount: Int) -> Bool {
        switch self {
        case .always: true
        case .whenConfigurationWindowsOpen: configurationWindowCount > 0
        case .never: false
        }
    }
}
