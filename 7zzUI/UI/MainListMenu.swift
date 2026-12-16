//
//  MainListMenu.swift
//  7zzUI
//
//  The context menu for the selected rows in the main window's list.
//

import AppKit
import QuickLook
import SwiftUI

/// The main list's context menu. The files and jobs among the selection,
/// and whether opening or revealing them would do anything, are worked
/// out by the list and handed in, as are changes to the list's own state.
struct MainListMenu: View {
    let model: AppModel
    let ids: Set<MainRow.ID>
    let files: [URL]
    let jobs: [Job]
    let canOpen: Bool
    let canReveal: Bool
    let onOpen: () -> Void
    let onQuickLook: (URL) -> Void
    let onReveal: () -> Void
    let onRemove: (Set<MainRow.ID>) -> Void

    var body: some View {
        if ids.isEmpty {
            // Blank space in the list, as in the Finder's.
            Button("Add Files…") { model.chooseItemsToStage() }
        } else {
            let hasCancellable = jobs.contains { !$0.isFinished }
            let itemURLs: [URL] = ids.compactMap { id in
                guard case .item(let url) = id else { return nil }
                return url
            }

            if canOpen {
                Button("Open") { onOpen() }
            }
            if ids.count == 1, let job = jobs.first {
                MainListJobMenu(model: model, job: job)
            }
            if let file = files.first {
                if files.count == 1 {
                    Button("Quick Look “\(file.lastPathComponent)”") { onQuickLook(file) }
                } else {
                    Button("Quick Look \(files.count) Items") { onQuickLook(file) }
                }
            }
            if canReveal {
                Button("Show in Finder") { onReveal() }
            }
            if !itemURLs.isEmpty {
                Button("Extract Anyway") { model.moveToExtract(itemURLs) }
            }
            if !files.isEmpty || hasCancellable {
                Divider()
            }
            if ids.count == 1, let job = jobs.first, job.canPause {
                Button(job.isPaused ? "Resume" : "Pause") { job.togglePause() }
            }
            if hasCancellable {
                Button("Cancel") { jobs.forEach { $0.cancel() } }
            }
            if !files.isEmpty {
                // Only the gathered files: a job isn't removed, it is stopped.
                Button("Remove from List") { onRemove(Set(ids.filter { !$0.isJob })) }
            }
        }
    }
}

/// What a single job offers beyond the common items. Opening it shows
/// what it made, so browsing the archive it worked on is its own item.
struct MainListJobMenu: View {
    let model: AppModel
    let job: Job

    var body: some View {
        if let report = job.testReport {
            Button("Show Report") { model.shownTestReport = report }
        }
        if let archive = job.browsableArchive {
            Button("Show Contents") { model.browse([archive]) }
            if !job.isTest {
                Button("Test") { model.test([archive]) }
            }
        }
    }
}
