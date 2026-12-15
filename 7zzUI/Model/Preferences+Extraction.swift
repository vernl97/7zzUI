//
//  Preferences+Extraction.swift
//  7zzUI
//
//  What happens once an extraction has written its result.
//

import Foundation

/// What a finished job does with its result.
nonisolated enum PostExtractionAction: String, CaseIterable, Identifiable, Sendable {
    case nothing
    case reveal
    case open
    /// Open the destination folder only when it is not the archive's folder.
    case openWhenDifferent

    var id: String { rawValue }

    var title: String {
        switch self {
        case .nothing: String(localized: "Do nothing")
        case .reveal: String(localized: "Show in Finder")
        case .open: String(localized: "Open folder")
        case .openWhenDifferent:
            String(localized: "Open destination folder unless next to the archive")
        }
    }
}
