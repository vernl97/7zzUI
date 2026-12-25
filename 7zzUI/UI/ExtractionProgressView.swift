//
//  ExtractionProgressView.swift
//  7zzUI
//
//  A compact progress window shown when extracting archives or compressing
//  files without opening the main window. Modelled on the Finder's own copy
//  window: one row per job, rows leave as they finish, and the window goes
//  with the last one.
//

import AppKit
import SevenZipCore
import SwiftUI
import UniformTypeIdentifiers

struct ExtractionProgressView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsCancelAll = false

    var body: some View {
        @Bindable var model = model
        let jobs = model.progressJobs
        // What the Finder keeps on screen: work still to do, and anything
        // that went wrong. A clean finish or a cancel just leaves.
        let rows = jobs.filter { !$0.isFinished || $0.state == .failed || $0.finishedWithSkips }
        let isActive = jobs.contains { !$0.isFinished }
        // Only one OK answers Return, as only one alert would.
        let firstFinishedID = rows.first(where: \.isFinished)?.id

        // One scroll view at every count, sized to its rows up to a cap:
        // switching between a plain list and a fixed-height scroll view
        // shrank the window when a fifth job arrived, and rebuilt the rows.
        // A LazyVStack only where the rows are past that cap: it estimates its
        // height from the first row, which left a window sized to its rows up
        // to 7 pt off once failures and progress mixed. Past it, rows out of
        // sight need not load icons and measure text.
        ScrollView {
            if rows.count > Self.eagerRowLimit {
                LazyVStack(spacing: 0) { rowList(rows, defaultID: firstFinishedID) }
            } else {
                VStack(spacing: 0) { rowList(rows, defaultID: firstFinishedID) }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityIdentifier(AccessibilityID.Progress.jobList)
        // The Finder's window shows no scroller. Ours showed one over a
        // single row: the hidden title bar's inset leaves the content a few
        // points taller than the view, so it counted as scrollable. Three
        // rows, even three failures, stay under the 400 pt cap.
        .scrollIndicators(rows.count > 3 ? .automatic : .hidden)
        .frame(maxHeight: 400)
        .fixedSize(horizontal: false, vertical: true)
        // Measured against the Finder's copy window on screenshots.
        .frame(minWidth: 404)
        // The title bar is hidden like the Finder's, but the title still
        // names the window in the Window menu and Mission Control.
        .navigationTitle(title(jobs: jobs, isActive: isActive))
        // A grey zoom button, as on the Finder's copy window: there is
        // nothing to zoom to or take full screen.
        .background {
            NoZoom(rowCount: rows.count)
        }
        .background {
            // Esc, which the Finder's window has no button for either.
            Button("Cancel All") {
                if jobs.count(where: { !$0.isFinished }) > 1 {
                    confirmsCancelAll = true
                } else if isActive {
                    model.cancelProgressJobs()
                } else {
                    dismiss()
                }
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier(AccessibilityID.Progress.cancelAllButton)
            .focusable(false)
            .opacity(0)
            .accessibilityHidden(true)
        }
        // One stray key must not end every job in the list.
        .confirmationDialog("Cancel all jobs?", isPresented: $confirmsCancelAll) {
            Button("Cancel All", role: .destructive) { model.cancelProgressJobs() }
            Button("Keep Going", role: .cancel) {}
        }
        // Queued prompts appear here one after another as each finishes.
        .sheet(item: $model.progressPasswordPrompt) { PasswordSheet(prompt: $0) }
        .onAppear {
            model.setProgressWindowOpen(true)
            model.activateProgressWindowIfNeeded()
        }
        .onDisappear {
            model.setProgressWindowOpen(false)
        }
        .onChange(of: rows.isEmpty, initial: true) {
            if rows.isEmpty {
                dismiss()
            }
        }
    }

    /// More rows than this are always taller than the 400 pt cap.
    private static let eagerRowLimit = 8

    private func rowList(_ rows: [Job], defaultID: Job.ID?) -> some View {
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, job in
            if index > 0 {
                Divider()
            }
            ExtractionProgressRow(job: job, isDefault: job.id == defaultID)
        }
    }

    /// The static scene title said "Extracting" even over a list of failures.
    private func title(jobs: [Job], isActive: Bool) -> String {
        let compressing = jobs.contains(where: \.isCompression)
        let extracting = jobs.contains(where: \.isExtraction)
        let mixed = compressing && extracting
        if isActive {
            guard jobs.count > 1 else {
                if mixed { return String(localized: "Working") }
                return compressing ? String(localized: "Compressing") : String(localized: "Extracting")
            }
            // Finished jobs plus the ones running or paused right now: with
            // one job at a time that is the same "next" position as before,
            // and with several running it counts all of them.
            let finished = jobs.count(where: \.isFinished)
            let active = jobs.count(where: \.isActive)
            let current = max(1, min(jobs.count, finished + active))
            if mixed { return String(localized: "Working \(current) of \(jobs.count)") }
            return compressing
                ? String(localized: "Compressing \(current) of \(jobs.count)")
                : String(localized: "Extracting \(current) of \(jobs.count)")
        }
        let failed = jobs.filter { $0.state == .failed }
        if !failed.isEmpty {
            return failed.allSatisfy(\.isCompression)
                ? String(localized: "Compression Failed")
                : String(localized: "Extraction Failed")
        }
        let skipped = jobs.filter(\.finishedWithSkips)
        if !skipped.isEmpty {
            return skipped.allSatisfy(\.isCompression)
                ? String(localized: "Compression Finished with Warnings")
                : String(localized: "Extraction Finished with Warnings")
        }
        if mixed { return String(localized: "Working") }
        return compressing ? String(localized: "Compressing") : String(localized: "Extracting")
    }
}

#if DEBUG
    @MainActor
    private func makePreviewModel(configure: () -> [Job]) -> AppModel {
        let suite = "Preview-\(UUID().uuidString)"
        let prefs = Preferences(defaults: UserDefaults(suiteName: suite)!)
        let model = AppModel(preferences: prefs)
        model.seedProgressPreview(configure())
        return model
    }

    #Preview("Extracting") {
        let model = makePreviewModel {
            let job = Job(.extract(archive: URL(filePath: "/tmp/ProjectBackup.7z")))
            job.begin()
            job.totalBytes = 120_000_000
            job.completedBytes = 48_000_000
            job.seedSecondsRemainingForPreview(300)
            job.currentPath = "Sources/Engine/ArchiveCore.cpp"
            job.destinationFolder = URL(filePath: "/tmp/Downloads")
            return [job]
        }
        ExtractionProgressView()
            .environment(model)
    }

    #Preview("Multiple Jobs") {
        let model = makePreviewModel {
            let done = Job(.extract(archive: URL(filePath: "/tmp/Assets.zip")))
            done.begin()
            done.finish(
                ArchiveOutcome(files: 42, folders: 5, bytes: 18_400_000),
                at: URL(filePath: "/tmp/Assets"))

            let running = Job(.extract(archive: URL(filePath: "/tmp/ProjectBackup.7z")))
            running.begin()
            running.totalBytes = 120_000_000
            running.completedBytes = 48_000_000
            running.currentPath = "Sources/Engine/ArchiveCore.cpp"
            running.destinationFolder = URL(filePath: "/tmp/Downloads")

            let waiting = Job(.extract(archive: URL(filePath: "/tmp/Logs.tar.xz")))

            return [done, running, waiting]
        }
        ExtractionProgressView()
            .environment(model)
    }

    #Preview("Failed") {
        let model = makePreviewModel {
            let failed = Job(.extract(archive: URL(filePath: "/tmp/CorruptArchive.7z")))
            failed.begin()
            failed.fail(
                NSError(
                    domain: NSCocoaErrorDomain,
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "The archive is damaged."]))
            return [failed]
        }
        ExtractionProgressView()
            .environment(model)
    }
    #Preview("Skipped Entries") {
        let model = makePreviewModel {
            let job = Job(.extract(archive: URL(filePath: "/tmp/Photos.zip")))
            job.begin()
            let skipped = NSError(
                domain: NSCocoaErrorDomain, code: 1,
                userInfo: [
                    NSFilePathErrorKey: "/tmp/Photos/IMG_0042.HEIC",
                    NSLocalizedDescriptionKey: "Data error",
                ])
            job.finish(
                ArchiveOutcome(files: 41, bytes: 92_000_000, entryErrors: [skipped]),
                at: URL(filePath: "/tmp/Photos"))
            return [job]
        }
        ExtractionProgressView()
            .environment(model)
    }
#endif
