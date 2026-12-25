//
//  PermissionStatusIcon.swift
//  7zzUI
//
//  The warning beside a permission that is off or not working.
//

import SwiftUI

/// Healthy rows stay quiet; only problems get an icon.
struct PermissionStatusIcon: View {
    let status: PermissionCheck.Status

    var body: some View {
        switch status {
        case .ok:
            EmptyView()
        case .warning:
            icon("exclamationmark.triangle.fill", .orange)
                .accessibilityLabel(Text("Needs attention"))
        case .problem:
            icon("xmark.octagon.fill", .red)
                .accessibilityLabel(Text("Not working"))
        }
    }

    private func icon(_ name: String, _ tint: Color) -> some View {
        Image(systemName: name)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(tint)
    }
}
