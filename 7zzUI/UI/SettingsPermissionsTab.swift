//
//  SettingsPermissionsTab.swift
//  7zzUI
//
//  The Finder extension's state, and the folders 7zzUI may write to without
//  asking again.
//

import FinderSync
import SwiftUI

struct SettingsPermissionsTab: View {
    @Environment(AppModel.self) private var model
    /// Nil until the first check is done.
    let permissions: PermissionSnapshot?
    let refresh: () -> Void
    @State private var confirmsForgetAll = false

    var body: some View {
        Form {
            if let finderChecks = permissions?.finderChecks, !finderChecks.isEmpty {
                Section("Finder") {
                    ForEach(finderChecks) { permissionRow($0) }
                }
            }
            Section {
                if let permissions {
                    if permissions.folderChecks.isEmpty {
                        Text("No folders allowed yet")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(permissions.folderChecks) { permissionRow($0) }
                    FolderAccessButtons(
                        homeGranted: permissions.homeGranted,
                        canForgetAll: !FolderAccess.shared.grantedFolders.isEmpty,
                        allowHome: allowHome,
                        allowFolder: allowFolder,
                        forgetAll: { confirmsForgetAll = true })
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                }
            } header: {
                Text("Folders")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(
                        "Folders protected by macOS itself, such as the Photos library, stay closed to every app whatever you allow here. 7zzUI skips them and says so."
                    )
                    Text("External drives are not inside your home folder, so each drive needs its own grant once.")
                }
            }
        }
        .formStyle(.grouped)
        // A job may have been given a folder since the window opened.
        .onAppear(perform: refresh)
        .confirmationDialog("Forget all allowed folders?", isPresented: $confirmsForgetAll) {
            Button("Forget All Folders", role: .destructive) {
                FolderAccess.shared.forgetEverything()
                refresh()
            }
        } message: {
            Text("7zzUI will ask again the next time it needs to write to them.")
        }
    }

    private func permissionRow(_ check: PermissionCheck) -> some View {
        LabeledContent {
            switch check.action {
            case .manageFinderExtension:
                Button(check.status == .ok ? "Manage…" : "Turn On…") {
                    FIFinderSyncController.showExtensionManagementInterface()
                }
                .controlSize(.small)
                .accessibilityLabel(
                    check.status == .ok
                        ? Text("Manage \(check.title)")
                        : Text("Turn on \(check.title)"))
            case .forget(let folder):
                Button("Remove", role: .destructive) {
                    FolderAccess.shared.forget(folder)
                    refresh()
                }
                .controlSize(.small)
                .accessibilityLabel(Text("Remove access to \(folder.lastPathComponent)"))
            case nil:
                EmptyView()
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                // Healthy rows stay quiet; only problems get an icon. The fixed
                // slot keeps titles aligned either way.
                Image(systemName: symbol(check.status))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(tint(check.status))
                    .opacity(check.status == .ok ? 0 : 1)
                    .frame(width: 20)
                    .accessibilityLabel(statusLabel(check.status))
                VStack(alignment: .leading, spacing: 2) {
                    Text(check.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(check.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func allowFolder() {
        Task {
            _ = await model.askWritableFolder(
                message: String(
                    localized:
                        "Choose a folder 7zzUI may use without asking. Everything inside it is included: your home folder covers almost everything."
                ),
                suggesting: PermissionReport.realHome)
            refresh()
        }
    }

    private func allowHome() {
        Task {
            _ = await model.askWritableFolder(
                message: String(
                    localized:
                        "Choose your home folder so 7zzUI can write beside archives anywhere inside it. Everything in it is included: Desktop, Documents and Downloads too."
                ),
                suggesting: PermissionReport.realHome)
            refresh()
        }
    }

    private func symbol(_ status: PermissionCheck.Status) -> String {
        switch status {
        case .ok: "checkmark.circle"
        case .warning: "exclamationmark.triangle.fill"
        case .problem: "xmark.octagon.fill"
        }
    }

    private func tint(_ status: PermissionCheck.Status) -> Color {
        switch status {
        case .ok: .green
        case .warning: .orange
        case .problem: .red
        }
    }

    private func statusLabel(_ status: PermissionCheck.Status) -> String {
        switch status {
        case .ok: String(localized: "OK")
        case .warning: String(localized: "Needs attention")
        case .problem: String(localized: "Not working")
        }
    }
}
