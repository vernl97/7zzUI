//
//  SettingsGeneralTab.swift
//  7zzUI
//
//  Appearance, what opening an archive from the Finder does, and updates.
//

import SevenZipCore
import SwiftUI

struct SettingsGeneralTab: View {
    @Bindable var preferences: Preferences
    @Bindable private var updater = Updater.shared

    init(preferences: Preferences) {
        self.preferences = preferences
    }

    var body: some View {
        SettingsForm {
            Picker(selection: $preferences.appearance) {
                ForEach(AppearanceChoice.allCases) { choice in
                    Text(choice.title).tag(choice)
                }
            } label: {
                SettingsLabel("Appearance")
            }
            Picker(selection: $preferences.dockVisibility) {
                ForEach(DockVisibility.allCases) { choice in
                    Text(choice.title).tag(choice)
                }
            } label: {
                SettingsLabel("Dock icon")
            }

            SettingsGap()

            Picker(selection: $preferences.openAction) {
                ForEach(OpenAction.allCases) { action in
                    Text(action.title).tag(action)
                }
            } label: {
                SettingsLabel("Open from Finder")
            }
            Toggle(
                "Bring 7zzUI to the front when a task starts",
                isOn: $preferences.bringToFrontOnTaskStart)

            if updater.isAvailable {
                SettingsGap()

                LabeledContent {
                    Toggle(
                        "Check for updates automatically",
                        isOn: $updater.automaticallyChecksForUpdates)
                } label: {
                    SettingsLabel("Updates")
                }
                Button("Check Now") { updater.checkForUpdates() }
                    .fitsItsTitle()
                    .disabled(!updater.canCheckForUpdates)
            }
        }
    }
}
