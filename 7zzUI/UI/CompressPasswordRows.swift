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
                        if draft.showsPassword {
                            TextField("Password:", text: $draft.password, prompt: Text(verbatim: ""))
                        } else {
                            SecureField("Password:", text: $draft.password, prompt: Text(verbatim: ""))
                        }
                    }
                    .roundedTextFieldStyle()
                    .labelsHidden()
                    .focused($passwordFocused)
                    // Swapping the field view drops first responder; only the
                    // person already typing there gets it back, not someone
                    // who clicked the eye on the way past.
                    .onChange(of: draft.showsPassword) { passwordFocused = returnsFocus }

                    Button {
                        returnsFocus = passwordFocused
                        draft.showsPassword.toggle()
                    } label: {
                        Image(systemName: draft.showsPassword ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(draft.showsPassword ? Text("Hide password") : Text("Show password"))
                }
            } else {
                Text("\(draft.formatName) archives cannot be encrypted.")
                    .foregroundStyle(.secondary)
            }
        }
        if draft.supportsPassword {
            // Always in place while the password is hidden, so typing one does
            // not resize the panel under the person's hands.
            if !draft.showsPassword {
                FormRow("Verify:") {
                    SecureField("Verify:", text: $draft.passwordConfirmation, prompt: Text(verbatim: ""))
                        .roundedTextFieldStyle()
                        .labelsHidden()
                        .disabled(draft.password.isEmpty)
                }
            }
            if draft.formatName == "zip" {
                FormRow("Encryption:") {
                    Picker("Encryption:", selection: $draft.zipEncryption) {
                        Text(verbatim: "AES-256").tag(ZipEncryption.aes256)
                        Text("ZipCrypto (weak, for older apps)").tag(ZipEncryption.zipCrypto)
                    }
                    .labelsHidden()
                    .disabled(draft.password.isEmpty)
                }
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
