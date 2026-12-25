//
//  SettingsView.swift
//  7zzUI
//

import AppKit
import SevenZipCore
import SwiftUI

/// What the Finder Menu and Permissions tabs show, as of one check.
struct PermissionSnapshot: Sendable {
    var finderChecks: [PermissionCheck] = []
    var folderChecks: [PermissionCheck] = []
    var homeGranted = false
}

/// What Settings has to ask the system or the disk for. The two halves load
/// apart, so a folder on a server that is not answering does not hold up the
/// formats, and in each an answer overtaken by a newer question is dropped.
@Observable
final class SettingsModel {
    private(set) var handlers: [String: SettingsFormatsTab.Handler] = [:]
    var picked: Set<String> = []
    private(set) var handlersLoaded = false
    /// Nil until the first check is done.
    private(set) var permissions: PermissionSnapshot?
    @ObservationIgnored private var handlersRequest = 0
    @ObservationIgnored private var permissionsRequest = 0

    private var ours: Set<String> { Set(handlers.filter { $0.value.isOurs }.keys) }

    /// After Apply: newer than any refresh still on its way.
    func setHandlers(_ new: [String: SettingsFormatsTab.Handler]) {
        handlersRequest += 1
        handlers = new
        handlersLoaded = true
        picked = ours
    }

    /// Another app may have taken a type back while we were away; a table the
    /// person has not touched follows, an edited one stays.
    func refreshHandlers(load: () async -> [String: SettingsFormatsTab.Handler]) async {
        handlersRequest += 1
        let request = handlersRequest
        let new = await load()
        guard request == handlersRequest else { return }
        let untouched = !handlersLoaded || picked == ours
        handlers = new
        handlersLoaded = true
        if untouched { picked = ours }
    }

    func refreshPermissions(load: () async -> PermissionSnapshot) async {
        permissionsRequest += 1
        let request = permissionsRequest
        let new = await load()
        guard request == permissionsRequest else { return }
        permissions = new
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    // periphery:ignore - read and written only through the $binding the Formats tab has
    @State private var isApplying = false
    @State private var state = SettingsModel()
    @State private var height = SettingsHeight()

    var body: some View {
        @Bindable var state = state
        // Tabs, as in every Mac app's settings window: one page of eight
        // sections read as a long form rather than as settings, and the
        // toolbar tabs are what the system draws for a Settings scene.
        // The state stays here, above the tabs, so an unticked format or a
        // permission list survives a switch to another tab and back.
        // All tabs share one width and each has its own height, as in Safari.
        TabView {
            SettingsGeneralTab(preferences: model.preferences)
                .settingsTab(.general, in: height)
                .tabItem { Label("General", systemImage: "gearshape") }
            SettingsFormatsTab(
                picked: $state.picked,
                handlers: state.handlers,
                isApplying: $isApplying,
                isLoaded: state.handlersLoaded,
                handlersChanged: { state.setHandlers($0) }
            )
            .settingsTab(.formats, in: height)
            .tabItem { Label("Formats", systemImage: "doc.on.doc") }
            SettingsExtractTab(preferences: model.preferences)
                .settingsTab(.extract, in: height)
                .tabItem { Label("Extract", systemImage: "arrow.down.doc") }
            SettingsCompressTab(preferences: model.preferences)
                .settingsTab(.compress, in: height)
                .tabItem { Label("Compress", systemImage: "doc.zipper") }
            SettingsJobsTab(preferences: model.preferences)
                .settingsTab(.jobs, in: height)
                .tabItem { Label("Jobs", systemImage: "slider.horizontal.3") }
            SettingsPasswordsTab(preferences: model.preferences)
                .settingsTab(.passwords, in: height)
                .tabItem { Label("Passwords", systemImage: "key") }
            if FinderIntegration.isInstalled {
                SettingsFinderMenuTab(
                    preferences: model.preferences,
                    checks: state.permissions?.finderChecks ?? []
                )
                .settingsTab(.finderMenu, in: height)
                .tabItem { Label("Finder Menu", systemImage: "contextualmenu.and.cursorarrow") }
            }
            SettingsPermissionsTab(
                permissions: state.permissions,
                refresh: refreshPermissions
            )
            .settingsTab(.permissions, in: height)
            .tabItem { Label("Permissions", systemImage: "hand.raised") }
        }
        .accessibilityIdentifier(AccessibilityID.Settings.tabs)
        .onAppear(perform: refresh)
        // Asked again whenever the app comes back to the front: these switches
        // live in System Settings, and that is where the person just was.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private func refresh() {
        Task { await state.refreshHandlers(load: SettingsFormatsTab.currentHandlers) }
        refreshPermissions()
    }

    private func refreshPermissions() {
        Task {
            await state.refreshPermissions {
                PermissionSnapshot(
                    finderChecks: await PermissionReport.finderChecks(),
                    folderChecks: await PermissionReport.folderChecks(),
                    homeGranted: await FolderAccess.shared.prepare(PermissionReport.realHome))
            }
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
