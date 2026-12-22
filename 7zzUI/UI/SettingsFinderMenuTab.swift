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
                    "Add to 7z Archive and Add to Zip Archive compress at once, with the preset you used last and no password."
                )
            }
            Section {
                Toggle("Group the items under 7zzUI", isOn: menu.usesSubmenu)
                Toggle("Show in external volumes", isOn: menu.showsInExternalVolumes)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(
                        "Mounted disk images count as external volumes. If Finder shows 7zzUI's icon for a volume in the sidebar, turn this off."
                    )
                    Text(
                        "Changes show the next time you right-click in the Finder. Turn on 7zzUI's Finder extension in Permissions if the menu is missing."
                    )
                }
            }
        }
        .formStyle(.grouped)
    }
}
