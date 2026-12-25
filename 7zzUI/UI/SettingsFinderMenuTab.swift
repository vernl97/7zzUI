//
//  SettingsFinderMenuTab.swift
//  7zzUI
//
//  Whether the Finder shows 7zzUI's contextual menu, and which items are in it.
//

import FinderSync
import SevenZipCore
import SwiftUI

struct SettingsFinderMenuTab: View {
    @Bindable var preferences: Preferences
    /// Empty until the first check is done.
    let checks: [PermissionCheck]

    var body: some View {
        let menu = $preferences.finderMenu
        return SettingsForm {
            ForEach(checks) { statusRow($0) }

            SettingsGap()

            toggles("For archives", FinderAction.allCases.filter(\.needsArchives))

            SettingsGap()

            toggles("For any file or folder", FinderAction.allCases.filter { !$0.needsArchives })
            SettingsCaption(
                "Add to 7z Archive and Add to Zip Archive use your last preset, without a password."
            )

            SettingsGap()

            Toggle("Group the items under 7zzUI", isOn: menu.usesSubmenu)
            Toggle("Show in external volumes", isOn: menu.showsInExternalVolumes)
            SettingsCaption(
                "If the Finder shows 7zzUI's icon on volumes in the sidebar, turn off external volumes."
            )
        }
    }

    private func statusRow(_ check: PermissionCheck) -> some View {
        LabeledContent {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                PermissionStatusIcon(status: check.status)
                if case .manageFinderExtension = check.action {
                    Text(check.detail)
                    Button(check.status == .ok ? "Manage…" : "Turn On…") {
                        FIFinderSyncController.showExtensionManagementInterface()
                    }
                    .fitsItsTitle()
                    .accessibilityLabel(
                        check.status == .ok
                            ? Text("Manage \(check.title)")
                            : Text("Turn on \(check.title)"))
                } else {
                    // What is wrong and how to fix it can take several lines.
                    Text(check.detail)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: SettingsMetrics.captionWidth, alignment: .leading)
                }
            }
        } label: {
            Text("\(Text(verbatim: check.title)):")
        }
    }

    /// The label sits beside the first checkbox, the rest follow below it.
    @ViewBuilder
    private func toggles(_ title: LocalizedStringKey, _ actions: [FinderAction]) -> some View {
        let enabled = $preferences.finderMenu.enabled
        ForEach(actions) { action in
            if action == actions.first {
                LabeledContent {
                    Toggle(action.title, isOn: enabled[member: action])
                } label: {
                    SettingsLabel(title)
                }
            } else {
                Toggle(action.title, isOn: enabled[member: action])
            }
        }
    }
}
