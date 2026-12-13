//
//  SettingsView.swift
//  7zzUI
//

import AppKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var isApplying = false
    @State private var handlers = SettingsGeneralTab.currentHandlers()
    @State private var picked = Set(SettingsGeneralTab.currentHandlers().filter { $0.value.isOurs }.keys)
    @State private var finderChecks: [PermissionCheck] = []
    @State private var folderChecks: [PermissionCheck] = []

    var body: some View {
        // Tabs, as in every Mac app's settings window: one page of eight
        // sections read as a long form rather than as settings, and the
        // toolbar tabs are what the system draws for a Settings scene.
        // The state stays here, above the tabs, so an unticked format or a
        // permission list survives a switch to another tab and back.
        // All tabs share one window size, so switching tabs does not
        // resize the window.
        TabView {
            SettingsGeneralTab(
                preferences: model.preferences,
                picked: $picked,
                handlers: $handlers,
                isApplying: $isApplying
            )
            .tabItem { Label("General", systemImage: "gearshape") }
            SettingsExtractTab(preferences: model.preferences)
                .tabItem { Label("Extract", systemImage: "arrow.down.doc") }
            SettingsCompressTab(preferences: model.preferences, isApplying: isApplying)
                .tabItem { Label("Compress", systemImage: "doc.zipper") }
            SettingsPasswordsTab(preferences: model.preferences)
                .tabItem { Label("Passwords", systemImage: "key") }
            if FinderIntegration.isInstalled {
                SettingsFinderMenuTab(preferences: model.preferences)
                    .tabItem { Label("Finder Menu", systemImage: "contextualmenu.and.cursorarrow") }
            }
            SettingsPermissionsTab(
                finderChecks: $finderChecks,
                folderChecks: $folderChecks
            )
            .tabItem { Label("Permissions", systemImage: "hand.raised") }
        }
        .frame(width: 500, height: 600)
        .onAppear(perform: refreshPermissions)
        // Asked again whenever the app comes back to the front: these switches
        // live in System Settings, and that is where the person just was.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Another app may have taken a type back while we were away; a
            // table the person has not touched follows, an edited one stays.
            let untouched = picked == Set(handlers.filter { $0.value.isOurs }.keys)
            handlers = SettingsGeneralTab.currentHandlers()
            if untouched { picked = Set(handlers.filter { $0.value.isOurs }.keys) }
            refreshPermissions()
        }
    }

    private func refreshPermissions() {
        finderChecks = PermissionReport.finderChecks()
        folderChecks = PermissionReport.folderChecks()
    }

    /// `a, b ,, c` → `["a", "b", "c"]`. `Icon\r`, the Finder's custom icon
    /// file, is written as `Icon\r` here and stored with its real carriage
    /// return.
    static func names(from text: String) -> [String] {
        text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\r", with: "\r") }
            .filter { !$0.isEmpty }
    }
}

#if DEBUG
    #Preview {
        let prefs = Preferences(defaults: UserDefaults(suiteName: "Preview-\(UUID().uuidString)")!)
        return SettingsView()
            .environment(AppModel(preferences: prefs))
    }
#endif
