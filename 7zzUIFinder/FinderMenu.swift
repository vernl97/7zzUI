//
//  FinderMenu.swift
//  7zzUIFinder
//
//  The 7zzUI submenu in the Finder's contextual menu.
//
//  This extension does no work of its own: it decides which items make sense
//  for the selection, and hands the choice to the app. The engine stays in the
//  app, where the queue, the password sheet and the folder grants already are.
//

import AppKit
import FinderSync
import OSLog
import SevenZipCore

private let finderMenuSettingsChanged: CFNotificationCallback = { _, _, _, _, _ in
    Task { @MainActor in FinderMenu.updateDirectories() }
}

final class FinderMenu: FIFinderSync {
    /// The bundle that carries this extension: `7zzUI.app/Contents/PlugIns/…`.
    private let appURL = Bundle.main.bundleURL
        .deletingLastPathComponent()  // PlugIns
        .deletingLastPathComponent()  // Contents
        .deletingLastPathComponent()  // 7zzUI.app

    override init() {
        super.init()
        FinderMenuHeartbeat.beat(always: true)
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Self.updateDirectories()
            }
        }
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nil,
            finderMenuSettingsChanged,
            FinderMenuSettings.changedNotification as CFString,
            nil,
            .deliverImmediately)
        // After the observer: the menu trusts this copy, so a change made
        // while it loads has to announce itself.
        Self.updateDirectories()
    }

    private final class SettingsCache: @unchecked Sendable {
        private let lock = NSLock()
        private var value = FinderMenuSettings.standard

        var settings: FinderMenuSettings {
            get {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
            set {
                lock.lock()
                defer { lock.unlock() }
                value = newValue
            }
        }
    }

    private static let settingsCache = SettingsCache()

    // Static so the @Sendable observers above need no non-Sendable `self`.
    fileprivate static func updateDirectories() {
        let settings = FinderMenuSettings.load()
        Self.settingsCache.settings = settings
        let volumes =
            settings.showsInExternalVolumes
            ? FileManager.default.mountedVolumeURLs(
                includingResourceValuesForKeys: nil,
                options: [.skipHiddenVolumes]) ?? []
            : []
        FIFinderSyncController.default().directoryURLs = settings.directoryURLs(mountedVolumes: volumes)
    }

    // MARK: - Menu

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForItems,
            let items = FIFinderSyncController.default().selectedItemURLs(), !items.isEmpty
        else { return nil }
        FinderMenuHeartbeat.beat()

        let settings = Self.settingsCache.settings
        let allArchives =
            settings.needsArchiveCheck && items.allSatisfy(Self.looksLikeArchive)
        let actions = settings.actions(forArchives: allArchives)
        guard !actions.isEmpty else { return nil }

        // Archive commands first, then the ones that work on anything, with a
        // line between the two groups when both are there.
        let target = NSMenu(title: settings.usesSubmenu ? "7zzUI" : "")
        for (index, action) in actions.enumerated() {
            if index > 0, action.needsArchives != actions[index - 1].needsArchives {
                target.addItem(.separator())
            }
            target.addItem(item(title(for: action, items: items), action))
        }
        guard settings.usesSubmenu else { return target }

        let root = NSMenuItem(title: "7zzUI", action: nil, keyEquivalent: "")
        root.image = symbolImage("archivebox")
        root.submenu = target
        let menu = NSMenu(title: "")
        menu.addItem(root)
        return menu
    }

    /// The one-click compressions say what they will make, as 7-Zip's do:
    /// `Add to “Notes.7z”`.
    private func title(for action: FinderAction, items: [URL]) -> String {
        guard let format = action.quickFormat else { return action.title }
        // The app keeps a plain file's own extension (`notes.txt.zip`) and only
        // drops one that is itself an archive's, so the title says the same.
        let stem =
            items.count == 1
            ? ArchiveExtensions.stem(of: items[0].lastPathComponent)
            : String(localized: "Archive")
        return String(localized: "Add to “\(stem).\(format)”")
    }

    private func item(_ title: String, _ action: FinderAction) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
        item.target = self
        item.tag = FinderAction.allCases.firstIndex(of: action) ?? -1
        return item
    }

    /// FinderSync serializes menu item images as TIFF over XPC without preserving
    /// `isTemplate`, so a plain template SF Symbol rasterizes black even in Dark Mode.
    /// Applying a `.labelColor` palette resolves it for the current appearance first.
    private func symbolImage(_ name: String) -> NSImage? {
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
            return nil
        }
        let config = NSImage.SymbolConfiguration(paletteColors: [.labelColor])
        return image.withSymbolConfiguration(config) ?? image
    }

    /// Menu items cross to the Finder and back over XPC, which keeps the
    /// title and tag but not `representedObject`, so the tag names the action.
    @objc private func choose(_ sender: NSMenuItem) {
        guard FinderAction.allCases.indices.contains(sender.tag) else { return }
        send(FinderAction.allCases[sender.tag])
    }

    // MARK: - Handing over

    private let log = Logger(subsystem: "com.lahloh.7zzUI", category: "finder")

    private func send(_ action: FinderAction) {
        guard let items = FIFinderSyncController.default().selectedItemURLs(), !items.isEmpty
        else { return }
        let appURL = self.appURL
        let log = self.log
        Task.detached(priority: .userInitiated) {
            let request: URL
            do {
                request = try FinderHandoff.post(action, for: items)
            } catch {
                log.error("could not leave the request for the app: \(error.localizedDescription, privacy: .public)")
                return
            }
            // The note must be fully on disk before the app is asked to read it.
            await MainActor.run {
                // Not the files themselves: this process cannot read them, and Launch
                // Services will not pass on what the sender has no access to.
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                NSWorkspace.shared.open(
                    [request], withApplicationAt: appURL,
                    configuration: configuration
                ) { _, error in
                    if let error {
                        FinderHandoff.discard(request)
                        log.error("could not open 7zzUI: \(error.localizedDescription, privacy: .public)")
                    }
                }
            }
        }
    }

    /// The same rule the app applies to a drop, by extension only: the menu is
    /// built while the Finder waits, so nothing here may touch the file.
    static func looksLikeArchive(_ url: URL) -> Bool {
        !url.hasDirectoryPath && ArchiveExtensions.matches(url.lastPathComponent)
    }
}
