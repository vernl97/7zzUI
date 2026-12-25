//
//  SettingsPermissionsTab.swift
//  7zzUI
//
//  The folders 7zzUI may write to without asking again.
//

import SwiftUI

struct SettingsPermissionsTab: View {
    @Environment(AppModel.self) private var model
    /// Nil until the first check is done.
    let permissions: PermissionSnapshot?
    let refresh: () -> Void
    @State private var confirmsForgetAll = false
    @State private var selected: PermissionCheck.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsListSection(title: Text("7zzUI may write to these folders:"), height: 220) {
                folderList
            } buttons: {
                FolderAccessButtons(
                    homeGranted: permissions?.homeGranted ?? true,
                    canRemove: selectedFolder != nil,
                    canForgetAll: !FolderAccess.shared.grantedFolders.isEmpty,
                    allowHome: allowHome,
                    allowFolder: allowFolder,
                    remove: removeSelected,
                    forgetAll: { confirmsForgetAll = true }
                )
                .disabled(permissions == nil)
            }
            Text("External drives need their own permission.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.horizontal, SettingsMetrics.margin)
                .padding(.bottom, SettingsMetrics.margin)
        }
        .padding(.top, SettingsMetrics.margin)
        .frame(width: SettingsMetrics.width)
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

    /// The selected folder, if it is one that can be taken off the list.
    private var selectedFolder: URL? {
        guard let check = permissions?.folderChecks.first(where: { $0.id == selected }),
            case .forget(let folder) = check.action
        else { return nil }
        return folder
    }

    private func removeSelected() {
        guard let folder = selectedFolder else { return }
        FolderAccess.shared.forget(folder)
        selected = nil
        refresh()
    }

    private var folderList: some View {
        List(permissions?.folderChecks ?? [], selection: $selected) { check in
            HStack(spacing: 6) {
                PermissionStatusIcon(status: check.status)
                Text(check.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 16)
                Text(check.detail)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(Text(check.detail))
            }
            .accessibilityElement(children: .combine)
        }
        .listStyle(.bordered)
        .overlay {
            if permissions == nil { ProgressView() }
        }
    }

    private func allowFolder() {
        Task {
            _ = await model.askWritableFolder(
                message: String(
                    localized:
                        "Choose a folder 7zzUI may use without asking, including everything inside it."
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
                        "Choose your home folder to let 7zzUI write anywhere inside it, including Desktop, Documents and Downloads."
                ),
                suggesting: PermissionReport.realHome)
            refresh()
        }
    }
}
