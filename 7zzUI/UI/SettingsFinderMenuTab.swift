//
//  SettingsFinderMenuTab.swift
//  7zzUI
//
//  Which items the Finder's contextual menu shows for 7zzUI.
//

import SwiftUI

struct SettingsFinderMenuTab: View {
    @Bindable var preferences: Preferences

    var body: some View {
        let menu = $preferences.finderMenu
        return Form {
            Section {
                ForEach(FinderAction.allCases.filter(\.needsArchives)) { toggle($0, menu: menu) }
            } header: {
                Text("For archives")
            }
            Section {
                ForEach(FinderAction.allCases.filter { !$0.needsArchives }) { toggle($0, menu: menu) }
            } header: {
                Text("For any file or folder")
            } footer: {
                Text(
                    "Add to 7z Archive and Add to Zip Archive compress at once, with the profile you used last and no password."
                )
            }
            Section {
                Toggle("Group the items under 7zzUI", isOn: menu.usesSubmenu)
            } footer: {
                Text(
                    "Changes show the next time you right-click in the Finder. Turn on 7zzUI's Finder extension in Permissions if the menu is missing."
                )
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        // Sized to its content, so a scroll bar can only be a few points
        // of rounding.
        .scrollDisabled(true)
    }

    private func toggle(_ action: FinderAction, menu: Binding<FinderMenuSettings>) -> some View {
        Toggle(
            action.title,
            isOn: Binding(
                get: { menu.wrappedValue.enabled.contains(action) },
                set: { isOn in
                    if isOn {
                        menu.wrappedValue.enabled.insert(action)
                    } else {
                        menu.wrappedValue.enabled.remove(action)
                    }
                }))
    }
}
