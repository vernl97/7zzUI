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
    @Binding var finderChecks: [PermissionCheck]
    @Binding var folderChecks: [PermissionCheck]
    @State private var confirmsForgetAll = false
    /// Refreshed on appear and after a grant, not per render: checking
    /// starts security scopes for granted folders.
    @State private var homeGranted = false

    var body: some View {
        Form {
            if !finderChecks.isEmpty {
                Section("Finder") {
                    ForEach(finderChecks) { permissionRow($0) }
                }
            }
            Section {
                if folderChecks.isEmpty {
                    Text("No folders allowed yet")
                        .foregroundStyle(.secondary)
                }
                ForEach(folderChecks) { permissionRow($0) }
                HStack {
                    if !homeGranted {
                        Button("Allow Home Folder…") { allowHome() }
                    }
                    Button("Allow a Folder…") { allowFolder() }
                    Spacer()
                    Button("Forget All Folders", role: .destructive) {
                        confirmsForgetAll = true
                    }
                    .disabled(FolderAccess.shared.grantedFolders.isEmpty)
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
        // Not sized to its content like the other tabs: the folder list grows
        // with every grant, and the window must not follow it.
        .frame(height: 440)
        .onAppear(perform: refreshSelf)
        .confirmationDialog("Forget all allowed folders?", isPresented: $confirmsForgetAll) {
            Button("Forget All Folders", role: .destructive) {
                FolderAccess.shared.forgetEverything()
                refreshSelf()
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
                    refreshSelf()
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

    private func refreshSelf() {
        finderChecks = PermissionReport.finderChecks()
        folderChecks = PermissionReport.folderChecks()
        homeGranted = FolderAccess.shared.prepare(PermissionReport.realHome)
    }

    private func allowFolder() {
        Task {
            _ = await model.askWritableFolder(
                message: String(
                    localized:
                        "Choose a folder 7zzUI may use without asking. Everything inside it is included: your home folder covers almost everything."
                ),
                suggesting: PermissionReport.realHome)
            refreshSelf()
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
            refreshSelf()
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
