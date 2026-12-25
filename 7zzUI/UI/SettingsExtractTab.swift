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
        SettingsForm {
            Picker(selection: $preferences.destinationPolicy) {
                ForEach(DestinationPolicy.allCases) { policy in
                    Text(policy.title).tag(policy)
                }
            } label: {
                SettingsLabel("Put files")
            }
            // Dimmed rather than hidden, so the window keeps its height.
            LabeledContent {
                HStack(spacing: 8) {
                    Text(
                        preferences.fixedDestination?.lastPathComponent
                            ?? String(localized: "Not chosen")
                    )
                    .foregroundStyle(preferences.fixedDestination == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 160, alignment: .leading)
                    Button("Choose…") { chooseFixedFolder() }
                    if preferences.fixedDestination != nil {
                        Button("Clear") { preferences.fixedDestination = nil }
                    }
                }
                .fitsItsTitle()
            } label: {
                SettingsLabel("Folder")
            }
            .disabled(preferences.destinationPolicy != .fixedFolder)

            SettingsGap()

            Picker(selection: $preferences.overwritePolicy) {
                ForEach(SZKOverwritePolicy.offered, id: \.rawValue) { policy in
                    Text(policy.title).tag(policy)
                }
            } label: {
                SettingsLabel("If file exists")
            }
            Picker(selection: $preferences.postExtractionAction) {
                ForEach(PostExtractionAction.allCases) { action in
                    Text(action.title).tag(action)
                }
            } label: {
                SettingsLabel("After extracting")
            }
            Toggle(
                "Move archive to Trash after extracting",
                isOn: $preferences.trashesArchiveAfterExtracting)

            SettingsGap()

            Toggle(
                "Always extract in a subfolder",
                isOn: $preferences.alwaysExtractsIntoSubfolder)
            SettingsCaption(
                "When off, archives with a single top-level item are extracted without a subfolder."
            )
            Toggle(
                "Recognize archives by their contents",
                isOn: $preferences.detectsArchiveContent)
            Toggle(
                "Inherit quarantine from downloaded files",
                isOn: $preferences.inheritsQuarantineFromDownloads)
            SettingsCaption(
                "macOS checks the extracted files like any other download."
            )
        }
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
