//
//  AppModel+Foregrounding.swift
//  7zzUI
//
//  Bringing the app forward when a compression or extraction begins.
//

import AppKit
import Foundation

extension AppModel {
    /// Brings 7zzUI to the front for a job that just began.
    ///
    /// Called by the queue only when `bringToFrontOnTaskStart` is on and the
    /// job is a compression or extraction.
    func bringToFrontForTaskStart(_ job: Job) {
        let trackedByProgress = progressJobIDs.contains(job.id)
        let hasWindow = hasVisibleWindow
        let window = hasWindow ? foregroundWindow(for: job, trackedByProgress: trackedByProgress) : nil

        if !hasWindow {
            let request: WindowRequest = trackedByProgress ? .progress : .main
            if !pendingWindows.contains(request) {
                show(request)
            }
        }
        foregroundWindow = window
        activateApplication()
    }

    private var hasVisibleWindow: Bool {
        if isMainWindowOpen || isProgressWindowOpen { return true }
        if progressWindowFromApp() != nil { return true }
        return hasOtherVisibleWindows
    }

    /// Prefer the progress window when this job is tracked there, otherwise
    /// an existing visible app window/main window.
    private func foregroundWindow(for job: Job, trackedByProgress: Bool) -> NSWindow? {
        let progress = progressWindowFromApp()
        let main = mainWindowFromApp()
        if trackedByProgress, let progress { return progress }
        if isMainWindowOpen, let main { return main }
        if let main { return main }
        if let progress { return progress }
        return otherVisibleWindowFromApp()
    }

    private func progressWindowFromApp() -> NSWindow? {
        guard let app = NSApp else { return nil }
        return app.windows.first { $0.isVisible && isProgressWindow($0) }
    }

    private func mainWindowFromApp() -> NSWindow? {
        guard let app = NSApp else { return nil }
        if let window = app.windows.first(where: { $0.isVisible && windowMatches($0, id: WindowID.main) }) {
            return window
        }
        if let window = app.mainWindow,
            window.isVisible, window.canBecomeMain, !isProgressWindow(window)
        {
            return window
        }
        return nil
    }

    private func otherVisibleWindowFromApp() -> NSWindow? {
        guard let app = NSApp else { return nil }
        return app.windows.first { $0.isVisible && $0.canBecomeMain && !isProgressWindow($0) }
    }

    private func isProgressWindow(_ window: NSWindow) -> Bool {
        windowMatches(window, id: WindowID.progress)
    }

    private func windowMatches(_ window: NSWindow, id: String) -> Bool {
        guard let raw = window.identifier?.rawValue else { return false }
        return raw == id || raw.hasPrefix("\(id)-")
    }
}
