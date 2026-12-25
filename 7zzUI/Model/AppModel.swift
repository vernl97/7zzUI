//
//  AppModel.swift
//  7zzUI
//
//  What the windows talk to: settings, the queue, and the two questions a
//  job can ask a person.
//

import AppKit
import Foundation
import Observation
import SevenZipKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class AppModel: JobInteraction {
    /// One instance, because there is one queue.
    ///
    /// The app delegate needs it before any window exists — a `.7z`
    /// double-clicked from the Finder arrives at `application(_:open:)`
    /// during launch — so passing it down from the scene is not an option.
    static let shared = AppModel()

    let preferences: Preferences
    let queue: JobQueue

    /// The password sheet currently up in the main window. Further requests
    /// wait in `queuedMainPasswordPrompts` so concurrent jobs do not overwrite
    /// each other's continuation.
    var mainPasswordPrompt: PasswordPrompt?
    /// Password prompts queued behind the one shown in the main window.
    @ObservationIgnored var queuedMainPasswordPrompts: [PasswordPrompt] = []
    /// The password sheet currently up in the extraction progress window.
    var progressPasswordPrompt: PasswordPrompt?
    /// Password prompts queued behind the one shown in the progress window.
    @ObservationIgnored var queuedProgressPasswordPrompts: [PasswordPrompt] = []
    /// Non-nil while the compress sheet is up.
    var compressionDraft: CompressionDraft?
    /// Files and folders gathered in the main window's "create archive"
    /// area, waiting for the person to say they have them all.
    var stagedItems: [URL] = []
    /// Archives gathered in the main window's "extract" area, waiting for
    /// the person to start the extraction.
    var stagedArchives: [URL] = []

    /// A window to open once there is a way to open one.
    enum WindowRequest: Equatable {
        case main
        case progress
        case browser(BrowserTarget)
        case checksums(ChecksumTarget)
    }

    /// SwiftUI only hands out `openWindow` inside a scene, and archives
    /// arrive from the Finder before any window exists — so the menu bar
    /// installs it, and anything that came in earlier waits here.
    @ObservationIgnored var openWindow: OpenWindowAction?
    @ObservationIgnored var pendingWindows: [WindowRequest] = []
    /// Whether anything has asked for a window since launch. If a Finder
    /// "Open With" only asked for a browser, the main window stays shut.
    @ObservationIgnored var hasRequestedWindow = false
    /// Counts the compress sheets asked for: only the last one is shown.
    @ObservationIgnored var compressionRequest = 0
    @ObservationIgnored var isMainWindowOpen = false
    @ObservationIgnored var isProgressWindowOpen = false
    @ObservationIgnored var shouldTerminateAfterProgress = false
    @ObservationIgnored var hasOtherOpenWindows: (() -> Bool)?
    /// How many configuration windows are currently visible. Injectable for
    /// tests; defaults to the live tracker.
    @ObservationIgnored var configurationWindowCount: @MainActor () -> Int = {
        ConfigurationWindowTracker.shared.visibleCount
    }
    @ObservationIgnored var onRequestTerminate: () -> Void = {
        Task { @MainActor in
            if let app = NSApp { app.terminate(nil) }
        }
    }
    /// Activates the app and raises the window chosen for a starting job.
    /// Tests replace this so they can observe activation without stealing focus.
    @ObservationIgnored var activateApplication: () -> Void = {}
    /// The window `bringToFrontForTaskStart(_:)` picked to raise.
    @ObservationIgnored var foregroundWindow: NSWindow?
    /// IDs of jobs currently tracked by the small extraction progress window.
    var progressJobIDs: [UUID] = [] {
        didSet { progressJobIDSet = Set(progressJobIDs) }
    }
    private(set) var progressJobIDSet: Set<UUID> = []
    /// Non-nil while a test report sheet is up in the main window.
    var shownTestReport: TestReport?

    init(preferences: Preferences? = nil) {
        let preferences = preferences ?? Preferences()
        self.preferences = preferences
        queue = JobQueue(preferences: preferences)
        queue.interaction = self
        queue.onEnqueue = { [weak self] jobs in
            let browserExtractions = jobs.filter {
                if case .extractEntries = $0.request { return true }
                return false
            }
            if !browserExtractions.isEmpty {
                self?.presentInProgressWindow(browserExtractions)
            }
        }
        queue.onIdle = { [weak self] in
            self?.handleQueueIdle()
        }
        queue.activateForTaskStart = { [weak self] job in
            self?.bringToFrontForTaskStart(job)
        }
        activateApplication = { [weak self] in
            guard let app = NSApp else { return }
            app.activate()
            self?.foregroundWindow?.makeKeyAndOrderFront(nil)
        }
    }
}
