//
//  SettingsPasswordsTab.swift
//  7zzUI
//
//  Whether the password prompt offers to remember a password in the Keychain.
//

import SwiftUI

struct SettingsPasswordsTab: View {
    @Bindable var preferences: Preferences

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
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        // Sized to its content, so a scroll bar can only be a few points
        // of rounding.
        .scrollDisabled(true)
    }
}
