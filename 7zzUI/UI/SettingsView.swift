//
//  SettingsView.swift
//  7zzUI
//

import AppKit
import SevenZipCore
import SwiftUI

/// One load of everything Settings shows that needs the system or disk.
struct SettingsSnapshot: Sendable {
    var handlers: [String: SettingsGeneralTab.Handler]
    var finderChecks: [PermissionCheck]
    var folderChecks: [PermissionCheck]
    var homeGranted: Bool
}

/// Settings state loaded off the main actor, with stale answers discarded
/// and an edited table left alone while an untouched one follows the system.
@MainActor @Observable
final class SettingsModel {
    var handlers: [String: SettingsGeneralTab.Handler] = [:]
    var picked: Set<String> = []
    private(set) var generalLoaded = false
    private(set) var finderChecks: [PermissionCheck] = []
    private(set) var folderChecks: [PermissionCheck] = []
    private(set) var permissionsLoaded = false
    private(set) var homeGranted = false
    @ObservationIgnored private var generation = 0

    /// The Apply command's fresh answer is newer than any refresh in flight.
    func setHandlers(_ new: [String: SettingsGeneralTab.Handler]) {
        generation += 1
        handlers = new
        picked = Set(new.filter { $0.value.isOurs }.keys)
    }

    func refresh(load: @MainActor () async -> SettingsSnapshot) async {
        generation += 1
        let id = generation
        let snapshot = await load()
        guard id == generation else { return }
        let untouched = picked == Set(handlers.filter { $0.value.isOurs }.keys)
        handlers = snapshot.handlers
        if untouched || !generalLoaded {
            picked = Set(snapshot.handlers.filter { $0.value.isOurs }.keys)
        }
        generalLoaded = true
        finderChecks = snapshot.finderChecks
        folderChecks = snapshot.folderChecks
        permissionsLoaded = true
        homeGranted = snapshot.homeGranted
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    // periphery:ignore - read and written only through the $binding the General tab has
    @State private var isApplying = false
    @State private var state = SettingsModel()

    var body: some View {
        @Bindable var state = state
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
                picked: $state.picked,
                handlers: $state.handlers,
                isApplying: $isApplying,
                isLoaded: state.generalLoaded,
                handlersChanged: { state.setHandlers($0) }
            )
            .tabItem { Label("General", systemImage: "gearshape") }
            SettingsExtractTab(preferences: model.preferences)
                .tabItem { Label("Extract", systemImage: "arrow.down.doc") }
            SettingsCompressTab(preferences: model.preferences)
                .tabItem { Label("Compress", systemImage: "doc.zipper") }
            SettingsJobsTab(preferences: model.preferences)
                .tabItem { Label("Jobs", systemImage: "slider.horizontal.3") }
            SettingsPasswordsTab(preferences: model.preferences)
                .tabItem { Label("Passwords", systemImage: "key") }
            if FinderIntegration.isInstalled {
                SettingsFinderMenuTab(preferences: model.preferences)
                    .tabItem { Label("Finder Menu", systemImage: "contextualmenu.and.cursorarrow") }
            }
            SettingsPermissionsTab(
                finderChecks: state.finderChecks,
                folderChecks: state.folderChecks,
                isLoaded: state.permissionsLoaded,
                homeGranted: state.homeGranted,
                refresh: { Task { await refresh() } }
            )
            .tabItem { Label("Permissions", systemImage: "hand.raised") }
        }
        .frame(width: 500, height: 600)
        .accessibilityIdentifier(AccessibilityID.Settings.tabs)
        .task { await refresh() }
        // Asked again whenever the app comes back to the front: these switches
        // live in System Settings, and that is where the person just was.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    private func refresh() async {
        await state.refresh {
            async let handlers = SettingsGeneralTab.currentHandlers()
            async let finderChecks = PermissionReport.finderChecks()
            async let folderChecks = PermissionReport.folderChecks()
            async let homeGranted = FolderAccess.shared.prepare(PermissionReport.realHome)
            let loadedHandlers = await handlers
            let loadedFinder = await finderChecks
            let loadedFolders = await folderChecks
            let loadedHome = await homeGranted
            return SettingsSnapshot(
                handlers: loadedHandlers,
                finderChecks: loadedFinder,
                folderChecks: loadedFolders,
                homeGranted: loadedHome)
        }
    }
}

#if DEBUG
    #Preview {
        let prefs = Preferences(defaults: UserDefaults(suiteName: "Preview-\(UUID().uuidString)")!)
        return SettingsView()
            .environment(AppModel(preferences: prefs))
    }
#endif
