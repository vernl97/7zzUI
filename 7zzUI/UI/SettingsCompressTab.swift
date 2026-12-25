//
//  SettingsCompressTab.swift
//  7zzUI
//
//  The default format, which files compression skips, whether links stay
//  links, and the saved presets.
//

import SevenZipCore
import SevenZipKit
import SwiftUI

struct SettingsCompressTab: View {
    @Bindable var preferences: Preferences
    /// The skipped names as typed. The preference holds the parsed list, and
    /// writing that back into the field mid-word took away each comma as it
    /// was typed.
    @State private var skippedNames = ""
    @State private var selectedPreset: CompressionProfile.ID?

    /// The writable formats in the order the compress panel offers them.
    private var writableFormatNames: [String] {
        let order = ["7z", "zip", "tar", "gzip", "bzip2", "xz", "wim"]
        return SevenZip.writableFormats
            .map(\.name)
            .sorted { (order.firstIndex(of: $0) ?? .max) < (order.firstIndex(of: $1) ?? .max) }
    }

    var body: some View {
        VStack(spacing: 0) {
            form
            SettingsListSection(title: SettingsLabel("Saved Presets").text, height: 120) {
                presetList
            } buttons: {
                Button("Remove") {
                    if let selectedPreset { preferences.deleteProfile(selectedPreset) }
                    selectedPreset = nil
                }
                .disabled(selectedPreset == nil)
            }
        }
    }

    private var form: some View {
        SettingsForm {
            Picker(selection: $preferences.defaultFormat) {
                ForEach(writableFormatNames, id: \.self) { name in
                    Text(name).tag(name)
                }
            } label: {
                SettingsLabel("Format")
            }

            SettingsGap()

            Toggle("Skip system files", isOn: $preferences.excludesSystemFiles)
            // Dimmed rather than hidden, so the window keeps its height.
            Group {
                LabeledContent {
                    TextField("Skipped names", text: $skippedNames, axis: .vertical)
                        .labelsHidden()
                        .lineLimit(2...4)
                        .frame(width: SettingsMetrics.checkboxIndent + SettingsMetrics.captionWidth)
                        .onAppear { skippedNames = preferences.excludedNamesText }
                        .onChange(of: skippedNames) { preferences.excludedNamesText = skippedNames }
                } label: {
                    SettingsLabel("Skipped names")
                }
                Text("Separate with commas. `*` and `?` work as in the Terminal.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: SettingsMetrics.captionWidth, alignment: .leading)
                Button("Restore Defaults") {
                    preferences.excludedNames = Preferences.defaultExcludedNames
                    skippedNames = preferences.excludedNamesText
                }
                .fitsItsTitle()
            }
            .disabled(!preferences.excludesSystemFiles)

            SettingsGap()

            Toggle("Keep symbolic links", isOn: $preferences.storesSymbolicLinks)
            SettingsCaption("When off, links are replaced by what they point to.")
            Toggle("Keep hard links", isOn: $preferences.storesHardLinks)
        }
    }

    private var presetList: some View {
        List(preferences.savedProfiles, selection: $selectedPreset) { profile in
            HStack {
                Text(profile.name)
                Spacer()
                Text("\(profile.format) · \(AdvancedSettings.title(ofLevel: profile.level))")
                    .foregroundStyle(.secondary)
            }
        }
        .listStyle(.bordered)
        .overlay {
            if preferences.savedProfiles.isEmpty {
                Text("No saved presets").foregroundStyle(.secondary)
            }
        }
    }
}
