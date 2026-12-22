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

    public var detail: String {
        switch self {
        case .always:
            String(localized: "The Dock icon is always shown.")
        case .whenConfigurationWindowsOpen:
            String(
                localized:
                    "The Dock icon stays hidden during normal use and appears while a configuration window, such as Settings or 7-Zip Engine, is open."
            )
        case .never:
            String(localized: "The Dock icon is never shown. Progress and other windows still appear.")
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
