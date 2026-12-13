//
//  SettingsCompressTab.swift
//  7zzUI
//
//  Which files compression skips, and whether links stay links.
//

import SevenZipKit
import SwiftUI

struct SettingsCompressTab: View {
    @Bindable var preferences: Preferences
    let isApplying: Bool

    /// The writable formats in the order the compress panel offers them.
    private var writableFormatNames: [String] {
        let order = ["7z", "zip", "tar", "gzip", "bzip2", "xz", "wim"]
        return SevenZip.writableFormats
            .map(\.name)
            .sorted { (order.firstIndex(of: $0) ?? .max) < (order.firstIndex(of: $1) ?? .max) }
    }

    var body: some View {
        let excludes = preferences.excludesSystemFiles
        let storesLinks = preferences.storesSymbolicLinks
        return Form {
            Section("Defaults") {
                Picker("Format", selection: $preferences.defaultFormat) {
                    ForEach(writableFormatNames, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
            }

            Section("Saved Presets") {
                if preferences.savedProfiles.isEmpty {
                    Text("No saved presets").foregroundStyle(.secondary)
                } else {
                    ForEach(preferences.savedProfiles) { profile in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(profile.name)
                                Text("\(profile.format) · \(profile.level)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Remove", role: .destructive) {
                                preferences.deleteProfile(profile.id)
                            }
                            .controlSize(.small)
                            .accessibilityLabel(Text("Remove \(profile.name)"))
                        }
                    }
                }
            }

            Section {
                Toggle("Skip system files", isOn: $preferences.excludesSystemFiles)
            }

            if excludes {
                Section {
                    // Label hidden: as a leading label it squeezed the names
                    // into a right-aligned column beside it.
                    TextField(
                        "Names",
                        text: Binding(
                            get: {
                                preferences.excludedNames.joined(separator: ", ").replacingOccurrences(
                                    of: "\r", with: "\\r")
                            },
                            set: { preferences.excludedNames = SettingsView.names(from: $0) }),
                        axis: .vertical
                    )
                    .labelsHidden()
                    .disabled(isApplying)
                    .lineLimit(2...4)
                    HStack {
                        Spacer()
                        Button("Restore Defaults") {
                            preferences.excludedNames = Preferences.defaultExcludedNames
                        }
                    }
                } header: {
                    Text("Skipped names")
                } footer: {
                    Text("Separate with commas. `*` and `?` work as in the Terminal.")
                }
            }

            Section {
                Toggle("Keep symbolic links", isOn: $preferences.storesSymbolicLinks)
                Toggle("Keep hard links", isOn: $preferences.storesHardLinks)
            } footer: {
                (storesLinks
                    ? Text("Links are stored as links.")
                    : Text("Links are replaced by what they point to."))
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        // Sized to its content, so a scroll bar can only be a few points
        // of rounding.
        .scrollDisabled(true)
    }
}
