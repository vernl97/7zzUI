//
//  FolderAccessButtons.swift
//  7zzUI
//
//  The folder grant buttons in Settings › Permissions.
//

import SwiftUI

/// One row when there is room, stacked when a longer translation or larger
/// text needs the width.
struct FolderAccessButtons: View {
    let homeGranted: Bool
    let canForgetAll: Bool
    let allowHome: () -> Void
    let allowFolder: () -> Void
    let forgetAll: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                if !homeGranted {
                    Button("Allow Home Folder…", action: allowHome)
                }
                Button("Allow a Folder…", action: allowFolder)
                Spacer(minLength: 8)
                forgetButton
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    if !homeGranted {
                        Button("Allow Home Folder…", action: allowHome)
                    }
                    Button("Allow a Folder…", action: allowFolder)
                }
                forgetButton
            }
        }
    }

    private var forgetButton: some View {
        Button("Forget All Folders", role: .destructive, action: forgetAll)
            .disabled(!canForgetAll)
    }
}
