//
//  AppModel+Windows.swift
//  7zzUI
//
//  The windows: showing them, and the extraction progress window's jobs.
//

import AppKit
import Foundation
import Observation
import SevenZipKit
import SwiftUI
import UniformTypeIdentifiers

extension AppModel {
    // MARK: - Windows

    func show(_ request: WindowRequest) {
        hasRequestedWindow = true
        if request != .progress {
            shouldTerminateAfterProgress = false
        }
        pendingWindows.append(request)
        drainPendingWindows()
    }

    /// For a request that will open its own window once it has finished
    /// asking — folder access, say — so launch leaves the main window shut.
    func expectWindow() {
        hasRequestedWindow = true
    }

    /// AppKit hands files over synchronously while routing is async: reserve
    /// the launch window decision now, so `didFinishLaunching` does not add
    /// the ordinary main window before the routing task asks for its own.
    func openFromFinder(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        expectWindow()
        Task { @MainActor in await open(urls) }
    }

    /// Called from the menu bar, which exists from launch on.
    func install(_ action: OpenWindowAction) {
        guard openWindow == nil else { return }
        openWindow = action
        // Not from inside the scene update that handed the action over.
        Task { @MainActor in self.drainPendingWindows() }
    }

    func setMainWindowOpen(_ open: Bool) {
        isMainWindowOpen = open
        if open {
            shouldTerminateAfterProgress = false
        }
    }

    var hasOtherVisibleWindows: Bool {
        if let override = hasOtherOpenWindows { return override() }
        if isMainWindowOpen { return true }
        guard let app = NSApp else { return false }
        return app.windows.contains { window in
            guard window.isVisible, window.canBecomeMain else { return false }
            if let id = window.identifier?.rawValue,
                id == WindowID.progress || id.hasPrefix("\(WindowID.progress)-")
            {
                return false
            }
            return true
        }
    }

    func handleQueueIdle() {
        // Closing the progress window mid-run hides it, it does not cancel.
        // A failure would otherwise finish unseen, possibly with no window
        // left at all, so bring the window back to say so.
        if !isProgressWindowOpen && hasProgressProblems {
            show(.progress)
        }
        terminateAfterProgressIfReady()
    }

    private func terminateAfterProgressIfReady() {
        guard shouldTerminateAfterProgress else { return }
        guard !queue.isBusy, !hasActiveProgressJobs, !hasProgressProblems else { return }
        shouldTerminateAfterProgress = false
        guard !hasOtherVisibleWindows else { return }
        onRequestTerminate()
    }

    #if DEBUG
        func seedProgressPreview(_ jobs: [Job]) {
            queue.seedForPreview(jobs)
            progressJobIDs = jobs.map(\.id)
        }
    #endif

    func setProgressWindowOpen(_ open: Bool) {
        isProgressWindowOpen = open
        if !open && !hasActiveProgressJobs {
            progressJobIDs = []
            terminateAfterProgressIfReady()
        }
    }

    var progressJobs: [Job] {
        guard !progressJobIDs.isEmpty else { return [] }
        let jobsByID = Dictionary(queue.jobs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return progressJobIDs.compactMap { jobsByID[$0] }
    }

    /// The progress window's "Cancel All": only its own jobs, not whatever
    /// the main window has queued.
    func cancelProgressJobs() {
        let jobs = progressJobs
        // Waiting ones first: cancelling the running job is asynchronous,
        // and the queue would otherwise start the next one in the meantime.
        for job in jobs where job.state == .waiting { job.cancel() }
        for job in jobs where job.state == .running || job.state == .paused { job.cancel() }
    }

    /// A finished row's ⓧ in the progress window: it has been seen, so it
    /// stops holding the window open (and stops blocking the quit after a
    /// Finder extraction).
    func dismissProgressJob(_ job: Job) {
        progressJobIDs.removeAll { $0 == job.id }
        terminateAfterProgressIfReady()
    }

    var hasActiveProgressJobs: Bool {
        guard !progressJobIDs.isEmpty else { return false }
        return queue.jobs.contains { job in
            progressJobIDs.contains(job.id) && !job.isFinished
        }
    }

    var hasProgressProblems: Bool {
        progressJobs.contains { $0.state == .failed || $0.finishedWithSkips }
    }

    func presentInProgressWindow(_ jobs: [Job]) {
        guard !jobs.isEmpty else { return }
        if !isProgressWindowOpen || (!hasActiveProgressJobs && !hasProgressProblems) {
            progressJobIDs = jobs.map(\.id)
        } else {
            progressJobIDs.append(contentsOf: jobs.map(\.id))
        }
        show(.progress)
        activateProgressWindowIfNeeded()
    }

    /// Whether a new job should surface through the progress window.
    func shouldPresentProgressWindow(explicit: Bool? = nil) -> Bool {
        DockProgressFallback.shouldPresentProgressWindow(
            explicit: explicit,
            isMainWindowOpen: isMainWindowOpen,
            visibility: preferences.dockVisibility,
            configurationWindowCount: configurationWindowCount()
        )
    }

    /// In hidden-Dock modes the progress window is the only job surface, so
    /// bring it forward without changing the accessory activation policy.
    func activateProgressWindowIfNeeded() {
        guard
            DockProgressFallback.hidesDockIcon(
                for: preferences.dockVisibility,
                configurationWindowCount: configurationWindowCount()
            )
        else { return }
        // Cooperative activate() is not granted to a background accessory app,
        // so the progress window (and any error it reports) stays behind the
        // active app. The legacy call still brings it to the front without
        // borrowing a Dock icon.
        NSApp?.activate(ignoringOtherApps: true)
    }

    private func drainPendingWindows() {
        guard let openWindow else { return }
        let requests = pendingWindows
        pendingWindows = []
        for request in requests {
            switch request {
            case .main: openWindow(id: WindowID.main)
            case .progress:
                openWindow(id: WindowID.progress)
                activateProgressWindowIfNeeded()
            case .browser(let target):
                RecentArchives.shared.record(target.url)
                openWindow(id: WindowID.browser, value: target)
            case .checksums(let target): openWindow(id: WindowID.checksums, value: target)
            }
        }
    }
}
