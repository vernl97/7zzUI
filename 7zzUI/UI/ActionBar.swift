//
//  ActionBar.swift
//  7zzUI
//
//  The bottom bar of the main window: starting what was gathered.
//

import AppKit
import QuickLook
import SwiftUI

/// The bottom bar: finished jobs on the left, starting on the right, one
/// default button — where a Mac window keeps the button that commits.
/// The list scrolls under it: see `edgeBar`.
struct ActionBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let hasArchives = !model.stagedArchives.isEmpty
        let hasItems = !model.stagedItems.isEmpty

        HStack(spacing: 8) {
            if model.queue.hasFinishedJobs {
                Button("Clear Finished") { model.queue.clearFinished() }
            }
            Spacer(minLength: 8)
            if hasArchives {
                Button("Start Extraction") { model.extractStaged() }
                    // Return starts whichever is alone; with both
                    // gathered, it is the archive, which asks first.
                    .keyboardShortcut(hasItems ? nil : .defaultAction)
            }
            if hasItems {
                Button("Create Archive…") { model.compressStaged() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}
