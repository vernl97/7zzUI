//
//  SettingsFinderMenuTab.swift
//  7zzUI
//
//  Which items the Finder's contextual menu shows for 7zzUI.
//

import SevenZipCore
import SwiftUI

struct SettingsFinderMenuTab: View {
    @Bindable var preferences: Preferences

    var body: some View {
        let menu = $preferences.finderMenu
        return Form {
            Section {
                ForEach(FinderAction.allCases.filter(\.needsArchives)) { action in
                    Toggle(action.title, isOn: menu.enabled[member: action])
                }
            } header: {
                Text("For archives")
            }
            Section {
                ForEach(FinderAction.allCases.filter { !$0.needsArchives }) { action in
                    Toggle(action.title, isOn: menu.enabled[member: action])
                }
            } header: {
                Text("For any file or folder")
            } footer: {
                Text(
                    "Add to 7z Archive and Add to Zip Archive use your last preset, without a password."
                )
            }
            Section {
                Toggle("Group the items under 7zzUI", isOn: menu.usesSubmenu)
                Toggle("Show in external volumes", isOn: menu.showsInExternalVolumes)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(
                        "If the Finder shows 7zzUI's icon on volumes in the sidebar, turn off external volumes."
                    )
                    Text(
                        "Menu missing? Turn it on in Permissions."
                    )
                }
            }
        }
        .formStyle(.grouped)
    }
}
