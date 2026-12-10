//
//  WelcomeView.swift
//  7zzUI
//
//  The sheet the first launch opens with: two questions only the person can
//  answer — whether archives should open in 7zzUI, and whether to add its
//  menu to the Finder's right-click — each a click away from being skipped.
//

import AppKit
import FinderSync
import SwiftUI
import UniformTypeIdentifiers

struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private enum Step {
        case defaultApp
        case finderMenu
    }

    @State private var step = Step.defaultApp
    @State private var isWorking = false
    /// Set when the system turned down part of the request.
    @State private var refusal: String?
    @State private var finderMenuEnabled = FIFinderSyncController.isExtensionEnabled
    /// Curated types another app still opens: one system dialog each.
    @State private var typesToChange = DefaultArchiveApp.typesToChange.count

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case .defaultApp: defaultApp
                case .finderMenu: finderMenu
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)

            Divider()
            HStack {
                Text(step == .defaultApp ? "1 of 2" : "2 of 2")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                buttons
            }
            .padding(16)
        }
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled()
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            finderMenuEnabled = FIFinderSyncController.isExtensionEnabled
            typesToChange = DefaultArchiveApp.typesToChange.count
        }
    }

    // MARK: - Steps

    private var defaultApp: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text("Open archives with 7zzUI?")
                    .font(.title2.bold())
                Text(
                    "Double-clicking a .zip, .7z, .rar or other common archive will open it here. Disc images keep opening as they do now."
                )
                // macOS asks once per type, with no way to answer for all.
                if typesToChange > 1 {
                    Text("macOS asks you to confirm each archive type separately: \(typesToChange) in all.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if typesToChange == 1 {
                    Text("macOS asks you to confirm this change.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("7zzUI already opens these archives.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("You can change this later in Settings, or for a single type in the Finder’s Get Info window.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let refusal {
                    Label(refusal, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var finderMenu: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: "contextualmenu.and.cursorarrow")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text("Add 7zzUI to the Finder’s menu?")
                    .font(.title2.bold())
                Text("Right-click files in the Finder to extract, open, test or compress them with 7zzUI.")
                Text(
                    "macOS asks you to allow this yourself: in System Settings, under Login Items & Extensions, turn on 7zzUI’s Finder extension, then come back here."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                Label(
                    finderMenuEnabled ? "Turned on" : "Not turned on yet",
                    systemImage: finderMenuEnabled ? "checkmark.circle.fill" : "circle.dashed"
                )
                .font(.caption)
                .foregroundStyle(finderMenuEnabled ? .green : .secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Buttons

    @ViewBuilder
    private var buttons: some View {
        switch step {
        case .defaultApp:
            if refusal != nil || typesToChange == 0 {
                Button("Continue") { step = .finderMenu }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Not Now") { step = .finderMenu }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isWorking)
                Button("Use 7zzUI") { makeDefault() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking)
            }
        case .finderMenu:
            if finderMenuEnabled {
                Button("Done") { finish() }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Not Now") { finish() }
                    .keyboardShortcut(.cancelAction)
                Button("Open System Settings…") {
                    FIFinderSyncController.showExtensionManagementInterface()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func makeDefault() {
        isWorking = true
        Task {
            let refused = await DefaultArchiveApp.makeDefault()
            isWorking = false
            if refused.isEmpty {
                step = .finderMenu
            } else {
                let names = refused.map { $0.preferredFilenameExtension.map { ".\($0)" } ?? $0.identifier }
                refusal = String(
                    localized:
                        "macOS did not let 7zzUI open these: \(names.formatted(.list(type: .and))). Try again from Settings."
                )
            }
        }
    }

    private func finish() {
        model.preferences.hasShownWelcome = true
        dismiss()
    }
}

#if DEBUG
    #Preview {
        let prefs = Preferences(defaults: UserDefaults(suiteName: "Preview-\(UUID().uuidString)")!)
        return WelcomeView()
            .environment(AppModel(preferences: prefs))
    }
#endif
