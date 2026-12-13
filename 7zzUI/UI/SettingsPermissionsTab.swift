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
    @Binding var confirmsForgetAll: Bool

    static func refresh(finderChecks: Binding<[PermissionCheck]>, folderChecks: Binding<[PermissionCheck]>) {
        finderChecks.wrappedValue = PermissionReport.finderChecks()
        folderChecks.wrappedValue = PermissionReport.folderChecks()
    }

    var body: some View {
        Form {
            Section("Finder") {
                ForEach(finderChecks) { permissionRow($0) }
            }
            Section {
                if folderChecks.isEmpty {
                    Text("No folders allowed yet")
                        .foregroundStyle(.secondary)
                }
                ForEach(folderChecks) { permissionRow($0) }
                HStack {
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
                Text(
                    "Folders protected by macOS itself, such as the Photos library, stay closed to every app whatever you allow here. 7zzUI skips them and says so."
                )
            }
        }
        .formStyle(.grouped)
        // Not sized to its content like the other tabs: the folder list grows
        // with every grant, and the window must not follow it.
        .frame(height: 440)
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
            case .forget(let folder):
                Button("Remove", role: .destructive) {
                    FolderAccess.shared.forget(folder)
                    refreshSelf()
                }
                .controlSize(.small)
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
        }
        .accessibilityElement(children: .combine)
    }

    private func refreshSelf() {
        Self.refresh(finderChecks: $finderChecks, folderChecks: $folderChecks)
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
