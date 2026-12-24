//
//  PasswordSheet.swift
//  7zzUI
//
//  The password never leaves this process: it goes from this field straight
//  into `ICryptoGetTextPassword2`. No argv, no temporary file, no subprocess.
//

import SwiftUI

// Laid out like Archive Utility's password sheet: no icon or headline, one
// sentence naming the archive, a labelled field and Cancel / OK. There is no
// public AppKit password panel to reuse, and NSAlert always draws the app
// icon, so this is SwiftUI matching that layout.
struct PasswordSheet: View {
    @Bindable var prompt: PasswordPrompt
    @FocusState private var focused: Bool
    @State private var showPassword = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            message
                .fixedSize(horizontal: false, vertical: true)

            // Plain rows, not a Grid: the Grid kept the field near its ideal width
            // even when made flexible. The hidden label copy indents the checkbox
            // to line up with the field in any language.
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("Password:")
                    // Empty prompt: the label beside it already says "Password:",
                    // and the system sheet shows no placeholder.
                    Group {
                        if showPassword {
                            TextField("Password", text: $prompt.password, prompt: Text(verbatim: ""))
                        } else {
                            SecureField("Password", text: $prompt.password, prompt: Text(verbatim: ""))
                        }
                    }
                    .labelsHidden()
                    .roundedTextFieldStyle()
                    .frame(maxWidth: .infinity)
                    .focused($focused)
                    .onSubmit(submit)
                    // Swapping the field view drops first responder; take it back.
                    .onChange(of: showPassword) { focused = true }
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Password:").hidden().accessibilityHidden(true)
                    Toggle(isOn: $showPassword) {
                        Text("Show Password")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .toggleStyle(.checkbox)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if prompt.offersKeychain {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("Password:").hidden().accessibilityHidden(true)
                        Toggle(isOn: $prompt.remember) {
                            Text("Remember in Keychain")
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .toggleStyle(.checkbox)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

            HStack(spacing: 12) {
                Spacer()
                Button(role: .cancel, action: prompt.cancel) {
                    Text("Cancel").frame(minWidth: 70)
                }
                .keyboardShortcut(.cancelAction)
                Button(action: submit) {
                    Text("OK").frame(minWidth: 70)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(prompt.password.isEmpty)
            }
        }
        .padding(20)
        .frame(minWidth: 380)
        .onAppear { focused = true }
        .interactiveDismissDisabled()
    }

    /// Return must not cancel the waiting job while OK is disabled.
    private func submit() {
        guard !prompt.password.isEmpty else { return }
        prompt.submit()
    }

    private var message: Text {
        prompt.incorrect
            ? Text(
                "The password for “\(prompt.archiveName)” did not work. If you are sure it is right, the archive may be damaged."
            )
            : Text("Enter the password for “\(prompt.archiveName)”.")
    }
}

#if DEBUG
    #Preview("Password") {
        PasswordSheet(
            prompt: PasswordPrompt(
                archiveName: "Secret.7z", incorrect: false,
                offersKeychain: true, finish: { _ in }))
    }

    #Preview("Incorrect") {
        PasswordSheet(
            prompt: PasswordPrompt(
                archiveName: "Secret.7z", incorrect: true,
                offersKeychain: false, finish: { _ in }))
    }
#endif
