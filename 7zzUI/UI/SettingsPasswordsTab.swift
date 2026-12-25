//
//  SettingsPasswordsTab.swift
//  7zzUI
//
//  Whether the password prompt offers to remember a password in the Keychain,
//  and which archives currently have one saved.
//

import AppKit
import SwiftUI

struct SettingsPasswordsTab: View {
    @Bindable var preferences: Preferences

    @State private var saved: [SavedArchivePassword] = []
    @State private var selected: SavedArchivePassword.ID?
    @State private var isConfirmingRemoveAll = false

    var body: some View {
        VStack(spacing: 0) {
            SettingsForm {
                Toggle(
                    "Offer to save in Keychain",
                    isOn: $preferences.offersKeychain)
                SettingsCaption(
                    "When off, saved passwords are ignored too. Moving an archive forgets its password."
                )
            }
            SettingsListSection(title: SettingsLabel("Saved Passwords").text, height: 200) {
                savedList
            } buttons: {
                Button("Remove") { removeSelected() }
                    .disabled(selected == nil)
                Button("Remove All…") { isConfirmingRemoveAll = true }
                    .disabled(saved.isEmpty)
            }
        }
        .confirmationDialog(
            "Remove all saved archive passwords?",
            isPresented: $isConfirmingRemoveAll
        ) {
            Button("Remove All", role: .destructive) {
                Task {
                    await PasswordStore.discardAll()
                    await refresh()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The archives will ask for their passwords again.")
        }
        .task {
            await refresh()
        }
        // Passwords can also be saved from a prompt while Settings is open;
        // coming back to the window is when the list can have changed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    private var savedList: some View {
        List(saved, selection: $selected) { item in
            HStack {
                Text(item.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 16)
                Text(item.folderPath)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(Text(item.folderPath))
            }
        }
        .listStyle(.bordered)
        .overlay {
            if saved.isEmpty {
                Text("No saved passwords").foregroundStyle(.secondary)
            }
        }
    }

    private func removeSelected() {
        guard let path = selected else { return }
        Task {
            await PasswordStore.discard(path: path)
            await refresh()
        }
    }

    private func refresh() async {
        saved = await PasswordStore.loadSavedArchives()
        if !saved.contains(where: { $0.id == selected }) { selected = nil }
    }
}
