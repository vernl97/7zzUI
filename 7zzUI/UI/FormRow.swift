//
//  FormRow.swift
//  7zzUI
//
//  One row of the save-panel options grid, and the label width it shares.
//

import SwiftUI

/// One row of the options grid: a grey, right-aligned label as in
/// the system save panel, and the control filling the rest. Without a label
/// the content sits under the controls, not under the labels.
struct FormRow<Content: View>: View {
    @Environment(\.formLabelWidth) private var labelWidth
    let label: LocalizedStringKey?
    @ViewBuilder let content: Content

    init(_ label: LocalizedStringKey? = nil, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        GridRow {
            Group {
                if let label {
                    Text(label).foregroundStyle(.secondary)
                        .frame(width: labelWidth, alignment: .trailing)
                } else {
                    // A zero-size spacer, not `gridCellUnsizedAxes`: an
                    // unsized cell in this column shrank the whole grid to
                    // its ideal width and centred it.
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            .gridColumnAlignment(.trailing)
            content
                .stretchesControls()
                .frame(width: Self.controlWidth, alignment: .leading)
        }
    }

    // Measured on the macOS 26 panel, whose accessory is centred under its
    // own form: these put the labels' trailing edge and the controls' end on
    // the same lines as "Save As:" / "Where:" and their fields above.
    static var minLabelWidth: CGFloat { 87 }
    static var controlWidth: CGFloat { 231 }
}

extension EnvironmentValues {
    /// The label column's width, the same in every grid of the options.
    @Entry var formLabelWidth: CGFloat = 87
}

extension View {
    /// Pop-ups and buttons span the column, as in the save panel; before
    /// macOS 26 they keep their fitted width.
    @ViewBuilder func stretchesControls() -> some View {
        if #available(macOS 26.0, *) {
            buttonSizing(.flexible)
        } else {
            self
        }
    }

    /// Undoes `stretchesControls` for a button that should hug its title.
    @ViewBuilder func fitsItsTitle() -> some View {
        if #available(macOS 26.0, *) {
            buttonSizing(.fitted)
        } else {
            self
        }
    }
}
