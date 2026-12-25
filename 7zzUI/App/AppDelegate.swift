//
//  AppDelegate.swift
//  7zzUI
//
//  The two ways into the app that SwiftUI does not cover: files opened from
//  the Finder, and the Services menu.
//

import AppKit
import SevenZipCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let services = ServicesProvider()
    /// Kept for the app's lifetime: the queue observation it holds is weak.
    private var dockProgress: DockProgress?
    /// Kept for the app's lifetime: it observes the Dock visibility preference.
    // periphery:ignore - never read; the retention above is the point
    private var dockActivation: DockActivationController?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before any window opens, even one for a file the launch came with.
        prepareWindows()
        startDockActivation()
    }

    private func startDockActivation() {
        guard let app = NSApp else { return }
        let controller = DockActivationController(
            application: app, preferences: AppModel.shared.preferences)
        let tracker = ConfigurationWindowTracker.shared
        tracker.onChange = { [weak self, weak controller] count in
            controller?.configurationWindowCount = count
            self?.dockProgress?.refresh()
        }
        tracker.onConfigurationWindowShown = { [weak self] window in
            self?.revealConfigurationWindowIfNeeded(window)
        }
        tracker.start()
        controller.configurationWindowCount = tracker.visibleCount
        controller.start()
        dockActivation = controller
    }

    /// In `.whenConfigurationWindowsOpen`, opening a configuration window
    /// must show the Dock icon and bring that window to the front.
    private func revealConfigurationWindowIfNeeded(_ window: NSWindow) {
        guard AppModel.shared.preferences.dockVisibility == .whenConfigurationWindowsOpen else {
            return
        }
        guard let app = NSApp else { return }
        if app.activationPolicy() != .regular {
            app.setActivationPolicy(.regular)
        }
        app.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = services
        AppModel.shared.preferences.applyAppearance()
        // A bar under the Dock icon while a job runs.
        let progress = DockProgress()
        progress.start()
        dockProgress = progress
        // Whatever a browser window left behind when it could not clean up.
        ArchiveBrowser.sweepAbandonedScratch()
        Task.detached(priority: .utility) { IntentScratch.sweep() }
        // Without this the entries in Info.plist only appear after the system
        // has re-scanned the app on its own schedule.
        NSUpdateDynamicServices()
        // Files opened from the Finder at launch arrive before this. If they
        // asked for no window of their own, this is an ordinary launch.
        if !AppModel.shared.hasRequestedWindow {
            AppModel.shared.show(.main)
        }
    }

    /// Coming back from the App Store or an installer is how an application
    /// that could open an entry gets here.
    func applicationDidBecomeActive(_ notification: Notification) {
        OpenWithApplications.forget()
    }

    /// No window comes back at the next launch. A restored browser would
    /// point at a file this launch has no sandbox access to, and a restored
    /// main window would come back behind it. `restorationBehavior` says
    /// this per scene, but only from macOS 15, and a scene builder has no
    /// `else` for older systems. SwiftUI does not ask the delegate's
    /// `shouldRestoreSecureApplicationState` either, so it is done window by
    /// window, at each one's first update. Waiting for it to become key or
    /// visible misses a window that stays behind another app's, or on
    /// another Space: it came back after a crash or a restart.
    /// Selector-based rather than a block on `.main`: Swift 6 rejects sending
    /// the non-Sendable notification into `MainActor.assumeIsolated`, and
    /// AppKit posts this one on the main thread anyway.
    private func prepareWindows() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowDidUpdate(_:)),
            name: NSWindow.didUpdateNotification, object: nil)
    }

    @objc private func windowDidUpdate(_ note: Notification) {
        guard let window = note.object as? NSWindow else { return }
        if window.isRestorable { window.isRestorable = false }
        // By default an open sheet makes ⌘Q do nothing at all, starting with
        // the first-launch questions. Panels and alerts keep the default: the
        // quit question is one of them, and must not be asked over itself.
        if window.isSheet, !(window is NSPanel), window.preventsApplicationTerminationWhenModal {
            window.preventsApplicationTerminationWhenModal = false
        }
    }

    /// The Dock icon with no window open: the main window, as ever — unless
    /// the progress window was closed while its extractions carry on, in
    /// which case that is what the click is looking for.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows {
            AppModel.shared.show(AppModel.shared.hasActiveProgressJobs ? .progress : .main)
        }
        return false
    }

    /// Double-clicking a `.7z`, dropping one on the Dock icon — or an item of
    /// the Finder's 7zzUI menu, which arrives as a `sevenzzui://` URL naming
    /// the request it left in the app group.
    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        let notes = urls.filter { $0.scheme == FinderHandoff.scheme }
        if !notes.isEmpty { takeNotes(notes, opensMainWindowIfStale: files.isEmpty) }
        guard !files.isEmpty else { return }
        AppModel.shared.openFromFinder(files)
        Task {
            let archives = await Task.detached(priority: .utility) {
                // From the end: only the last few stay in the list.
                Array(files.reversed().lazy.filter(ArchiveNaming.looksLikeArchive).prefix(RecentArchives.limit))
            }.value
            RecentArchives.shared.record(archives.reversed())
        }
    }

    /// Reads the requests the Finder's menu left, off the main actor, and
    /// carries them out.
    private func takeNotes(_ notes: [URL], opensMainWindowIfStale: Bool) {
        let model = AppModel.shared
        let hadWindow = model.hasRequestedWindow
        // Said now, not when `perform` gets round to it: the launch check for
        // an ordinary start runs before the task does.
        model.expectWindow()
        Task {
            let requests = await Task.detached(priority: .userInitiated) {
                notes.compactMap { FinderHandoff.take($0) }
            }.value
            for request in requests { Task { await model.perform(request) } }
            // A launch for a request too old to act on is an ordinary one.
            if requests.isEmpty, !hadWindow, opensMainWindowIfStale { model.show(.main) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        #if DEBUG
            // The tests run inside the app, whose icon is in the Dock like any
            // other: quitting it there failed the run part way through. XCTest
            // is only loaded for a test run, which ends without asking here.
            if NSClassFromString("XCTestCase") != nil { return .terminateCancel }
        #endif
        let queue = AppModel.shared.queue
        guard queue.isBusy else { return offerChangedCopiesThenQuit(sender) }

        let alert = NSAlert()
        alert.messageText = String(localized: "A job is still running.")
        alert.informativeText = String(
            localized: "Quitting stops it before it is finished. Files already extracted stay where they are.")
        // Return keeps the work: the button that loses it has to be chosen.
        alert.addButton(withTitle: String(localized: "Keep Going"))
        alert.addButton(withTitle: String(localized: "Quit Anyway")).hasDestructiveAction = true
        alert.alertStyle = .warning

        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        // The jobs get a moment to stop, which is when they delete what they
        // had built under a temporary name; gone at once, it stayed behind.
        Task {
            await queue.cancelAllAndWait()
            for browser in ArchiveBrowser.withChangedCopies { await browser.offerChangedCopies() }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func offerChangedCopiesThenQuit(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let browsers = ArchiveBrowser.withChangedCopies
        guard !browsers.isEmpty else { return .terminateNow }
        Task {
            for browser in browsers { await browser.offerChangedCopies() }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // MARK: - Dock menu

    /// Right-clicking the Dock icon: the three ways in, then what was
    /// opened last.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(dockItem(String(localized: "Open…"), action: #selector(openArchivesFromDock)))
        menu.addItem(dockItem(String(localized: "Extract…"), action: #selector(extractArchivesFromDock)))
        menu.addItem(dockItem(String(localized: "Compress…"), action: #selector(compressItemsFromDock)))

        let recents = RecentArchives.shared.entries.prefix(5)
        guard !recents.isEmpty else { return menu }
        menu.addItem(.separator())
        for entry in recents {
            let item = NSMenuItem(
                title: entry.name, action: #selector(openRecentFromDock(_:)), keyEquivalent: "")
            // Not a tag: the list may be rewritten while the menu is open.
            item.target = self
            item.representedObject = entry.id
            menu.addItem(item)
        }
        return menu
    }

    private func dockItem(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func openArchivesFromDock() {
        NSApp.activate()
        AppModel.shared.chooseArchivesToBrowse()
    }

    @objc private func extractArchivesFromDock() {
        NSApp.activate()
        AppModel.shared.chooseArchivesToExtract()
    }

    @objc private func compressItemsFromDock() {
        NSApp.activate()
        AppModel.shared.chooseItemsToCompress()
    }

    @objc private func openRecentFromDock(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
            let entry = RecentArchives.shared.entries.first(where: { $0.id == id })
        else { return }
        NSApp.activate()
        RecentArchives.shared.open(entry, using: AppModel.shared)
    }
}

/// Backs the Finder's Services menu. The selectors are named in Info.plist
/// under `NSServices` / `NSMessage`.
@MainActor
final class ServicesProvider: NSObject {
    // periphery:ignore - called by the Services menu, named in Info.plist (NSServices)
    @objc
    func extractArchives(
        _ pasteboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        guard let urls = fileURLs(on: pasteboard) else {
            error.pointee = String(localized: "7zzUI did not receive any files.") as NSString
            return
        }
        NSApp.activate()
        AppModel.shared.extract(urls, inProgressWindow: true, terminateWhenDone: true, fromFinder: true)
    }

    // periphery:ignore - called by the Services menu, named in Info.plist (NSServices)
    @objc
    func compressItems(
        _ pasteboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        guard let urls = fileURLs(on: pasteboard) else {
            error.pointee = String(localized: "7zzUI did not receive any files.") as NSString
            return
        }
        NSApp.activate()
        Task { await AppModel.shared.beginCompression(of: urls) }
    }

    private func fileURLs(on pasteboard: NSPasteboard) -> [URL]? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let urls =
            pasteboard.readObjects(
                forClasses: [NSURL.self],
                options: options) as? [URL] ?? []
        return urls.isEmpty ? nil : urls
    }
}
