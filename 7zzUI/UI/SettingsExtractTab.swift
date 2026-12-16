//
//  SettingsExtractTab.swift
//  7zzUI
//
//  Where extracted files go, and what happens when a name is taken.
//

import SevenZipKit
import SwiftUI

struct SettingsExtractTab: View {
    @Environment(AppModel.self) private var model
    @Bindable var preferences: Preferences

    var body: some View {
        Form {
            Section {
                Picker("Put files", selection: $preferences.destinationPolicy) {
                    ForEach(DestinationPolicy.allCases) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                if preferences.destinationPolicy == .fixedFolder {
                    LabeledContent("Folder") {
                        HStack(spacing: 8) {
                            Text(
                                preferences.fixedDestination?.lastPathComponent
                                    ?? String(localized: "Not chosen")
                            )
                            .foregroundStyle(preferences.fixedDestination == nil ? .secondary : .primary)
                            Button("Choose…") { chooseFixedFolder() }
                            if preferences.fixedDestination != nil {
                                Button("Clear") { preferences.fixedDestination = nil }
                            }
                        }
                    }
                }
                Picker("If file exists", selection: $preferences.overwritePolicy) {
                    ForEach(SZKOverwritePolicy.offered, id: \.rawValue) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                Picker("After extracting", selection: $preferences.postExtractionAction) {
                    ForEach(PostExtractionAction.allCases) { action in
                        Text(action.title).tag(action)
                    }
                }
                Toggle(
                    "Move archive to Trash after extracting",
                    isOn: $preferences.trashesArchiveAfterExtracting)
            }
            Section {
                Toggle(
                    "Always extract in a subfolder",
                    isOn: $preferences.alwaysExtractsIntoSubfolder)
            } footer: {
                Text(
                    "When off, an archive with just one top-level item extracts straight into the destination folder. When on, every archive gets its own folder named after it, even if the archive already contains a single folder."
                )
            }
            Section {
                Toggle(
                    "Recognize archives by their contents",
                    isOn: $preferences.detectsArchiveContent)
            } footer: {
                Text(
                    "Files without a known archive extension are checked for an archive signature before they are sorted."
                )
            }
            Section {
                Toggle(
                    "Inherit quarantine from downloaded files",
                    isOn: $preferences.inheritsQuarantineFromDownloads)
            } footer: {
                Text(
                    "Files extracted from an archive downloaded from the internet keep its quarantine attribute, so macOS checks apps and other files the same way it checks archives unpacked with Finder."
                )
            }
        }
        .formStyle(.grouped)
    }

    private func chooseFixedFolder() {
        Task {
            if let folder = await model.askWritableFolder(
                message: String(localized: "Choose the folder extractions should go into."), suggesting: nil)
            {
                model.preferences.fixedDestination = folder
            }
        }
    }
}
