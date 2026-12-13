//
//  CompressPasswordRows.swift
//  7zzUI
//
//  Password, header encryption and the Keychain opt-in.
//

import SwiftUI

/// The password rows of the compress panel's options grid.
struct CompressPasswordRows: View {
    @Bindable var draft: CompressionDraft
    @State private var showsPassword = false
    @State private var returnsFocus = false
    @FocusState private var passwordFocused: Bool

    var body: some View {
        FormRow("Password:") {
            if draft.supportsPassword {
                HStack(spacing: 6) {
                    // The title stays for VoiceOver; on screen the field
                    // is left blank like the panel's own, since the label
                    // beside it already says "Password:".
                    Group {
                        if showsPassword {
                            TextField("Password:", text: $draft.password, prompt: Text(verbatim: ""))
                        } else {
                            SecureField("Password:", text: $draft.password, prompt: Text(verbatim: ""))
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .focused($passwordFocused)
                    // Swapping the field view drops first responder; only the
                    // person already typing there gets it back, not someone
                    // who clicked the eye on the way past.
                    .onChange(of: showsPassword) { passwordFocused = returnsFocus }

                    Button {
                        returnsFocus = passwordFocused
                        showsPassword.toggle()
                    } label: {
                        Image(systemName: showsPassword ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(showsPassword ? Text("Hide password") : Text("Show password"))
                }
            } else {
                Text("\(draft.formatName) archives cannot be encrypted.")
                    .foregroundStyle(.secondary)
            }
        }
        if draft.supportsHeaderEncryption {
            FormRow {
                Toggle("Also hide the list of files", isOn: $draft.encryptsHeader)
                    .disabled(draft.password.isEmpty)
            }
        }
        if draft.preferences.offersKeychain && draft.supportsPassword {
            FormRow {
                Toggle("Remember in Keychain", isOn: $draft.rememberPassword)
                    .disabled(draft.password.isEmpty)
            }
        }
    }
}
