//
//  FinderIntegration.swift
//  7zzUI
//
//  Whether this build carries the Finder menu extension.
//
//  Debug builds leave the appex out (SEVENZZUI_EXCLUDED_EMBEDDED_EXTENSIONS
//  in the project) so running one never registers an extension with the
//  Finder, and so the installed copy's menu stays untouched. `make finder`
//  puts it back for testing. The UI reads this instead of offering a switch
//  that is not in this build.
//

import Foundation

nonisolated enum FinderIntegration {
    /// True when `Contents/PlugIns/7zzUIFinder.appex` exists. Checked once:
    /// the app bundle cannot gain the extension while it runs.
    static let isInstalled: Bool = {
        guard let plugins = Bundle.main.builtInPlugInsURL else { return false }
        return FileManager.default.fileExists(
            atPath: plugins.appending(component: "7zzUIFinder.appex").path)
    }()
}
