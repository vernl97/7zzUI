//
//  Preferences+OverwritePolicy.swift
//  7zzUI
//
//  Localized titles for overwrite policies.
//

import SevenZipKit

nonisolated extension SZKOverwritePolicy {
    var title: String {
        switch self {
        case .autoRename: String(localized: "Keep both")
        case .overwrite: String(localized: "Replace")
        case .skip: String(localized: "Skip")
        case .renameExisting: String(localized: "Rename what is there")
        case .ask: String(localized: "Ask")
        @unknown default: String(localized: "Keep both")
        }
    }

    /// The policies the UI offers. `.ask` needs a handler we do not install.
    static var offered: [SZKOverwritePolicy] { [.autoRename, .skip, .overwrite] }
}
