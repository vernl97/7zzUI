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
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        // Sized to its content, so a scroll bar can only be a few points
        // of rounding.
        .scrollDisabled(true)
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
