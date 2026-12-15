//
//  WelcomeView.swift
//  7zzUI
//
//  The sheet the first launch opens with: three questions only the person can
//  answer — whether archives should open in 7zzUI, whether to add its
//  menu to the Finder's right-click, and one folder grant that covers
//  everything inside the home folder — each a click away from being skipped.
//

import AppKit
import FinderSync
import SwiftUI
import UniformTypeIdentifiers

struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private enum Step: CaseIterable {
        case defaultApp
        case finderMenu
        case folderAccess
    }

    @State private var step = Step.defaultApp
    @State private var isWorking = false
    /// Set when the system turned down part of the request.
    @State private var refusal: String?
    @State private var finderMenuEnabled = FIFinderSyncController.isExtensionEnabled
    /// Curated types another app still opens: one system dialog each.
    @State private var typesToChange = DefaultArchiveApp.typesToChange.count

    /// The questions this build can actually ask. A Debug build without the
    /// Finder extension skips that step: System Settings would have no 7zzUI
    /// entry to switch on.
    private var steps: [Step] {
        Step.allCases.filter { $0 != .finderMenu || FinderIntegration.isInstalled }
    }

    private var stepNumber: Int {
        (steps.firstIndex(of: step) ?? 0) + 1
    }

    /// The last step's "Not Now" already ends setup; earlier steps need a way
    /// out that does not pretend to answer them.
    private var showsSkip: Bool { step != .folderAccess }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case .defaultApp: defaultApp
                case .finderMenu: finderMenu
                case .folderAccess: folderAccess
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)

            Divider()
            HStack {
                Text("\(stepNumber) of \(steps.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if showsSkip {
                    Button("Skip Setup") { finish() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(isWorking)
                }
                buttons
            }
            .padding(16)
        }
        .frame(minWidth: 500)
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
                        .symbolRenderingMode(.multicolor)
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

    private var folderAccess: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text("Let 7zzUI write next to your archives?")
                    .font(.title2.bold())
                Text(
                    "Extracting has to write files beside the archive. Allowing your home folder once lets 7zzUI write anywhere inside it — Desktop, Documents, Downloads and the rest — without asking again."
                )
                Text("External drives are not inside your home folder; you can allow one when 7zzUI first needs it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                Button("Continue") { advance(from: .defaultApp) }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Not Now") { advance(from: .defaultApp) }
                    .disabled(isWorking)
                Button("Use 7zzUI") { makeDefault() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking)
            }
        case .finderMenu:
            if finderMenuEnabled {
                Button("Done") { advance(from: .finderMenu) }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Not Now") { advance(from: .finderMenu) }
                Button("Open System Settings…") {
                    FIFinderSyncController.showExtensionManagementInterface()
                }
                .keyboardShortcut(.defaultAction)
            }
        case .folderAccess:
            Button("Not Now") { finish() }
                .keyboardShortcut(.cancelAction)
            Button("Allow the Home Folder…") { allowHome() }
                .keyboardShortcut(.defaultAction)
        }
    }

    private func makeDefault() {
        isWorking = true
        Task {
            let refused = await DefaultArchiveApp.makeDefault()
            isWorking = false
            if refused.isEmpty {
                advance(from: .defaultApp)
            } else {
                let names = refused.map { $0.preferredFilenameExtension.map { ".\($0)" } ?? $0.identifier }
                refusal = String(
                    localized:
                        "macOS did not let 7zzUI open these: \(names.formatted(.list(type: .and))). Try again from Settings."
                )
            }
        }
    }

    private func allowHome() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = String(
            localized:
                "Choose your home folder so 7zzUI can write beside archives anywhere inside it. Everything in it is included: Desktop, Documents and Downloads too."
        )
        panel.prompt = String(localized: "Use This Folder")
        panel.directoryURL = PermissionReport.realHome

        // A modal panel over this sheet looks wrong; sheet the panel on the
        // welcome window instead, as CompressPanel does.
        guard let window = NSApp.keyWindow else {
            if panel.runModal() == .OK, let chosen = panel.url {
                grant(chosen)
            }
            return
        }
        panel.beginSheetModal(for: window) { [self] response in
            guard response == .OK, let chosen = panel.url else { return }
            grant(chosen)
        }
    }

    private func grant(_ chosen: URL) {
        guard FolderAccess.shared.grant(chosen) else {
            let alert = NSAlert()
            alert.messageText = String(localized: "“\(chosen.lastPathComponent)” cannot be written to.")
            alert.informativeText =
                String(localized: "Choose a folder inside your home folder or on a writable drive.")
            alert.runModal()
            return
        }
        finish()
    }

    /// The next question this build has, or the end of the list.
    private func advance(from step: Step) {
        guard let index = steps.firstIndex(of: step), steps.indices.contains(index + 1) else {
            finish()
            return
        }
        self.step = steps[index + 1]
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
