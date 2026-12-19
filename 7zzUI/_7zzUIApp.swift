//
//  _7zzUIApp.swift
//  7zzUI
//
//  Created by Michele Diana on 21/09/2026.
//

import SwiftUI

@main
struct _7zzUIApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    var body: some Scene {
        // One main window, opened by hand: an archive opened from the
        // Finder to browse should bring up its browser and nothing else.
        // No window is restored either -- see the app delegate.
        Window("7zzUI", id: WindowID.main) {
            ContentView()
                .environment(model)
        }
        // Files from the Finder go to the app delegate, which decides.
        // Left to itself SwiftUI would open this window for each one.
        .handlesExternalEvents(matching: [])
        // The 520×400 minimum would squeeze the list, whose columns alone want 620.
        .defaultSize(width: 760, height: 520)
        .commands { SevenZzUICommands(model: model) }

        WindowGroup("Archive", id: WindowID.browser, for: BrowserTarget.self) { $target in
            if let target {
                BrowserWindow(target: target, model: model)
                    .environment(model)
            }
        }
        .defaultSize(width: 920, height: 580)
        .handlesExternalEvents(matching: [])

        WindowGroup("Checksums", id: WindowID.checksums, for: ChecksumTarget.self) { $target in
            if let target {
                ChecksumWindow(target: target)
            }
        }
        .defaultSize(width: 820, height: 420)
        .handlesExternalEvents(matching: [])

        Window("About 7zzUI", id: WindowID.about) {
            AboutView()
                .configurationWindow(.about)
        }
        .windowResizability(.contentSize)
        .handlesExternalEvents(matching: [])

        Window("Extracting", id: WindowID.progress) {
            ExtractionProgressView()
                .environment(model)
        }
        .windowResizability(.contentSize)
        // No title over the rows, as in the Finder's copy window.
        .windowStyle(.hiddenTitleBar)
        // Top-centre, where the Finder puts its own copy progress.
        .defaultPosition(UnitPoint(x: 0.5, y: 0.2))
        .handlesExternalEvents(matching: [])

        Window("7-Zip Engine", id: WindowID.engine) {
            EngineInfoView()
                .configurationWindow(.engine)
        }
        .defaultSize(width: 640, height: 480)
        .handlesExternalEvents(matching: [])

        Settings {
            SettingsView()
                .environment(model)
                .configurationWindow(.settings)
        }
    }
}

enum WindowID {
    static let main = "main"
    static let progress = "progress"
    static let about = "about"
    static let engine = "engine"
    static let browser = "browser"
    static let checksums = "checksums"
}

struct SevenZzUICommands: Commands {
    let model: AppModel
    private let updater = Updater.shared
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.browserActions) private var browserActions
    @FocusedValue(\.mainListActions) private var mainListActions
    @FocusedValue(\.checksumActions) private var checksumActions

    var body: some Commands {
        let _ = model.install(openWindow)
        // The standard panel has no room for the licences 7-Zip asks to be
        // shown with it.
        CommandGroup(replacing: .appInfo) {
            Button("About 7zzUI") { openWindow(id: WindowID.about) }
            if updater.isAvailable {
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
            }
        }
        CommandGroup(replacing: .newItem) {
            Button("Open…") { model.chooseArchivesToBrowse() }
                .keyboardShortcut("o")
            Menu("Open Recent") {
                ForEach(RecentArchives.shared.entries) { entry in
                    Button(entry.name) { RecentArchives.shared.open(entry, using: model) }
                }
                Divider()
                Button("Clear Menu") { RecentArchives.shared.clear() }
                    .disabled(RecentArchives.shared.entries.isEmpty)
            }
            Button("Extract…") { model.chooseArchivesToExtract() }
                .keyboardShortcut("e")
            Button("Compress…") { model.chooseItemsToCompress() }
                .keyboardShortcut("n")
            Divider()
            Button("Test Archive…") { model.chooseArchivesToTest() }
                .keyboardShortcut("t", modifiers: [.command, .option])
            Button("Checksums…") { model.chooseItemsForChecksums() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
        }
        CommandGroup(after: .newItem) {
            Button("New Folder") { browserActions?.newFolder() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(browserActions?.canEdit != true)
            Divider()
            Button("Save Checksums…") { checksumActions?.save() }
                .keyboardShortcut("s")
                .disabled(checksumActions?.canSave != true)
            Button("Cancel All Jobs") { model.queue.cancelAll() }
                .disabled(!model.queue.isBusy)
            Button("Clear Finished Jobs") { model.queue.clearFinished() }
                .disabled(!model.queue.hasFinishedJobs)
        }
        CommandGroup(after: .pasteboard) {
            // Only over a browser: everywhere else the system's own Copy does,
            // and a second one sat under it, greyed out.
            if let browserActions {
                Button("Copy") { browserActions.copySelection() }
                    .keyboardShortcut("c", modifiers: .command)
                    .disabled(!browserActions.canCopy)
                Divider()
            }
            Button("Copy Path") { browserActions?.copyPath() }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(browserActions?.hasSingleSelection != true)
            Divider()
            Button("Rename…") { browserActions?.renameSelection() }
                .disabled(browserActions?.canEdit != true || browserActions?.hasSingleSelection != true)
            // Not plain "Delete": the system's own sits a few items above.
            Button("Delete from Archive") { browserActions?.deleteSelection() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(browserActions?.canEdit != true || browserActions?.hasSelection != true)
            Button("Add Files…") { browserActions?.addFiles() }
                .disabled(browserActions?.canEdit != true)
            Divider()
            Button("Clear List") { mainListActions?.clear() }
                .disabled(mainListActions?.canClear != true)
        }
        CommandGroup(after: .toolbar) {
            Divider()
            Button(browserActions?.isInspectorShown == true ? "Hide Inspector" : "Show Inspector") {
                browserActions?.toggleInspector()
            }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(browserActions == nil)
            Button(browserActions?.isPathBarShown == true ? "Hide Path Bar" : "Show Path Bar") {
                browserActions?.togglePathBar()
            }
            .keyboardShortcut("p", modifiers: [.command, .option])
            .disabled(browserActions == nil)
            Button(browserActions?.isStatusBarShown == true ? "Hide Status Bar" : "Show Status Bar") {
                browserActions?.toggleStatusBar()
            }
            .keyboardShortcut("/", modifiers: .command)
            .disabled(browserActions == nil)
            Divider()
            Button("Larger Icons") { browserActions?.increaseIconSize() }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(browserActions?.canIncreaseIconSize != true)
            Button("Smaller Icons") { browserActions?.decreaseIconSize() }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(browserActions?.canDecreaseIconSize != true)
            Button("Default Icon Size") { browserActions?.resetIconSize() }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(browserActions?.canResetIconSize != true)
        }
        CommandMenu("Go") {
            Button("Back") { browserActions?.goBack() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(browserActions?.canGoBack != true)
            Button("Forward") { browserActions?.goForward() }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(browserActions?.canGoForward != true)
            Button("Enclosing Folder") { browserActions?.goUp() }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(browserActions?.canGoUp != true)
            Divider()
            // ⌘O is File › Open…, the panel, so ⌘↓ opens the selection in
            // the browser and the main list alike, as in the Finder.
            Button("Open") {
                if let browserActions { browserActions.openSelection() } else { mainListActions?.open() }
            }
            .keyboardShortcut(.downArrow, modifiers: .command)
            .disabled(!(browserActions?.canOpenSelection ?? mainListActions?.canOpen ?? false))
        }
        CommandGroup(after: .help) {
            Button("7-Zip Engine") { openWindow(id: WindowID.engine) }
        }
    }
}
