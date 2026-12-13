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
    @State private var isConfirmingRemoveAll = false

    var body: some View {
        Form {
            Section {
                Toggle(
                    "Offer to save in Keychain",
                    isOn: $preferences.offersKeychain)
            } footer: {
                Text(
                    "A password is saved only if you tick the box in the prompt. Turning this off also ignores saved passwords. They are tied to the archive's path, so moving the file forgets it."
                )
            }

            Section("Saved Passwords") {
                if saved.isEmpty {
                    Text("No saved passwords")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(saved) { item in
                        savedPasswordRow(item)
                    }
                }
                Button("Remove All…", role: .destructive) {
                    isConfirmingRemoveAll = true
                }
                .disabled(saved.isEmpty)
            }
        }
        .formStyle(.grouped)
        // Bounded rather than content-sized: a long list scrolls inside the
        // tab instead of pushing the settings window past the screen.
        .frame(height: 360)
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
        .onAppear {
            Task { await refresh() }
        }
        // Passwords can also be saved from a prompt while Settings is open;
        // coming back to the window is when the list can have changed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    private func savedPasswordRow(_ item: SavedArchivePassword) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                Text(item.folderPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(Text(item.folderPath))
            }
            Spacer(minLength: 8)
            Button("Remove", role: .destructive) {
                Task {
                    await PasswordStore.discard(path: item.path)
                    await refresh()
                }
            }
            .accessibilityLabel(Text("Remove saved password for \(item.name)"))
        }
    }

    private func refresh() async {
        saved = await PasswordStore.loadSavedArchives()
    }
}
