//
//  FinderHandoff.swift
//  SevenZipCore
//
//  How the Finder menu tells the app what to do. Shared via `SevenZipCore`.
//
//  The extension cannot simply open the files with the app: it is sandboxed
//  and has no access to them, and Launch Services refuses to hand on what the
//  sender cannot read. So it writes a note into the app group the two share —
//  what was chosen, on which paths — and opens `sevenzzui://finder/<id>`. The
//  app reads the note and reaches the files through the folders it has been
//  granted, asking for one only the first time.
//

import Foundation

public nonisolated enum FinderAction: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Extracts where the Settings say.
    case extract
    /// Asks where to put the files.
    case extractTo
    /// Next to the archive, without a wrapper folder when the archive has one root.
    case extractHere
    /// Next to the archive, always in a folder named after it.
    case extractToFolder
    /// Extracts a selection that does not look like archives.
    case forceExtract
    case browse
    case test
    case compress
    /// One click, no sheet: the default profile into `<name>.7z` / `<name>.zip`.
    case compress7z
    case compressZip
    case checksums

    public var id: String { rawValue }

    /// Only offered when everything selected looks like an archive.
    public var needsArchives: Bool {
        switch self {
        case .extract, .extractTo, .extractHere, .extractToFolder, .browse, .test: true
        case .forceExtract, .compress, .compress7z, .compressZip, .checksums: false
        }
    }

    /// What a new install shows: the items the menu had before it became
    /// configurable, so nobody's menu changes under them.
    public var isOnByDefault: Bool {
        switch self {
        case .extract, .browse, .test, .compress, .checksums: true
        case .extractTo, .extractHere, .extractToFolder, .forceExtract, .compress7z, .compressZip: false
        }
    }

    /// The format a one-click compression writes.
    public var quickFormat: String? {
        switch self {
        case .compress7z: "7z"
        case .compressZip: "zip"
        default: nil
        }
    }

    public var title: String {
        switch self {
        case .extract: String(localized: "Extract")
        case .extractTo: String(localized: "Extract To…")
        case .extractHere: String(localized: "Extract Here")
        case .extractToFolder: String(localized: "Extract to Folder")
        case .forceExtract: String(localized: "Extract Anyway")
        case .browse: String(localized: "Open Without Extracting")
        case .test: String(localized: "Test Archive")
        case .compress: String(localized: "Compress…")
        case .compress7z: String(localized: "Add to 7z Archive")
        case .compressZip: String(localized: "Add to Zip Archive")
        case .checksums: String(localized: "Checksums…")
        }
    }
}

/// Which items the Finder menu shows. The person chooses in the app's
/// Settings; the extension reads the choice each time it builds the menu.
///
/// A file in the shared app group rather than `UserDefaults(suiteName:)`: the
/// handoff and the heartbeat already live there, and a file has no preference
/// cache to go stale between two processes.
public nonisolated struct FinderMenuSettings: Codable, Equatable, Sendable {
    public var enabled: Set<FinderAction>
    /// Everything under one "7zzUI" item, or each item in the Finder's menu
    /// itself, as 7-Zip does on Windows.
    public var usesSubmenu: Bool
    /// Watch every mounted volume, not just the boot volume. Mounted disk
    /// images count as external volumes. Off keeps the menu on the boot volume
    /// only, which avoids a Finder bug that replaces those volumes' sidebar
    /// icons with 7zzUI's icon.
    public var showsInExternalVolumes: Bool

    public static let standard = FinderMenuSettings(
        enabled: Set(FinderAction.allCases.filter(\.isOnByDefault)), usesSubmenu: true,
        showsInExternalVolumes: true)

    public static let changedNotification = "com.lahloh.7zzUI.FinderMenuSettingsChanged"

    public init(enabled: Set<FinderAction>, usesSubmenu: Bool, showsInExternalVolumes: Bool = true) {
        self.enabled = enabled
        self.usesSubmenu = usesSubmenu
        self.showsInExternalVolumes = showsInExternalVolumes
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, usesSubmenu, showsInExternalVolumes
    }

    /// Settings saved before the external-volumes choice existed keep the menu
    /// where it always was.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decode(Set<FinderAction>.self, forKey: .enabled)
        usesSubmenu = try container.decode(Bool.self, forKey: .usesSubmenu)
        showsInExternalVolumes =
            try container.decodeIfPresent(Bool.self, forKey: .showsInExternalVolumes) ?? true
    }

    private static var file: URL? {
        FinderHandoff.directory?.deletingLastPathComponent().appending(component: "Finder Menu Items.json")
    }

    /// What is saved, or the defaults when nothing is or it cannot be read.
    public static func load() -> FinderMenuSettings {
        file.flatMap(saved(in:)) ?? .standard
    }

    private static func saved(in file: URL) -> FinderMenuSettings? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(FinderMenuSettings.self, from: data)
    }

    /// Writes `file` unless it says the same already. Whether it did.
    func write(to file: URL) -> Bool {
        guard Self.saved(in: file) != self else { return false }
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        do {
            try JSONEncoder().encode(self).write(to: file, options: .atomic)
        } catch {
            return false
        }
        return true
    }

    public func save() {
        guard let file = Self.file, write(to: file) else { return }
        // The extension may already be running; ask it to re-read its scope.
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(Self.changedNotification as CFString),
            nil, nil, true)
    }

    /// Whether `actions(forArchives:)` can depend on how the selection looks.
    /// When false, the menu need not inspect every selected item.
    public var needsArchiveCheck: Bool {
        enabled.contains { $0.needsArchives || $0 == .forceExtract }
    }

    /// The actions to show for a selection, in menu order.
    public func actions(forArchives allArchives: Bool) -> [FinderAction] {
        // `forceExtract` stands in for `extract` when the selection does not
        // look like archives, and never duplicates it when it does.
        FinderAction.allCases.filter { action in
            guard enabled.contains(action) else { return false }
            if action == .forceExtract { return !allArchives }
            return allArchives || !action.needsArchives
        }
    }

    /// The folders Finder asks this extension about. `/` covers the boot volume.
    public func directoryURLs(mountedVolumes: [URL]) -> Set<URL> {
        let bootVolume = URL(filePath: "/")
        guard showsInExternalVolumes else { return [bootVolume] }
        return Set(mountedVolumes).union([bootVolume])
    }
}

public nonisolated struct FinderHandoff: Codable, Sendable {
    public var id: UUID
    public var action: FinderAction
    public var paths: [String]
    public var date: Date

    public var urls: [URL] { paths.map { URL(filePath: $0) } }

    /// Long enough for a cold launch, short enough that an old note found
    /// lying around is not acted on.
    public static let lifetime: TimeInterval = 60

    public static let scheme = "sevenzzui"
    private static let host = "finder"

    /// `<team>.com.lahloh.7zzUI`, written into both Info.plists at
    /// build time so it always matches the entitlement.
    public static var groupID: String? {
        Bundle.main.object(forInfoDictionaryKey: "SevenZzUIAppGroup") as? String
    }

    /// One file per request, so two quick clicks cannot overwrite each other.
    public static let directory: URL? = {
        guard let groupID,
            let container = FileManager.default
                .containerURL(forSecurityApplicationGroupIdentifier: groupID)
        else { return nil }
        return container.appending(components: "Library", "Finder Requests", directoryHint: .isDirectory)
    }()

    public init(action: FinderAction, urls: [URL], now: Date = .now) {
        id = UUID()
        self.action = action
        paths = urls.map { $0.standardizedFileURL.path(percentEncoded: false) }
        date = now
    }

    public var url: URL { URL(string: "\(Self.scheme)://\(Self.host)/\(id.uuidString)")! }

    /// Writes the note and returns the URL that names it.
    public static func post(_ action: FinderAction, for urls: [URL], now: Date = .now) throws -> URL {
        guard let directory else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Notes are only deleted when the app reads them, so one whose open
        // failed, or whose app quit first, would otherwise stay for good.
        pruneExpired(now: now)
        let handoff = FinderHandoff(action: action, urls: urls, now: now)
        try JSONEncoder().encode(handoff)
            .write(to: directory.appending(component: "\(handoff.id.uuidString).json"), options: .atomic)
        return handoff.url
    }

    /// Removes notes past their lifetime. A little slack beyond it, so a note
    /// the app is just about to read is never taken from under it.
    public static func pruneExpired(now: Date = .now) {
        guard let directory,
            let files = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        for file in files where file.pathExtension == "json" {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            if let modified, now.timeIntervalSince(modified) > lifetime * 2 {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// Withdraws a note whose app never got to read it.
    public static func discard(_ url: URL) {
        guard let id = UUID(uuidString: url.lastPathComponent), let directory else { return }
        try? FileManager.default.removeItem(at: directory.appending(component: "\(id.uuidString).json"))
    }

    /// The note a `sevenzzui://finder/<id>` URL names, consumed. `nil` for any
    /// other URL, an unknown id, or a note past its lifetime.
    public static func take(_ url: URL, now: Date = .now) -> FinderHandoff? {
        guard url.scheme == scheme, url.host() == host,
            let id = UUID(uuidString: url.lastPathComponent),
            let directory
        else { return nil }
        let file = directory.appending(component: "\(id.uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        guard let data = try? Data(contentsOf: file),
            let handoff = try? JSONDecoder().decode(FinderHandoff.self, from: data),
            handoff.id == id, now.timeIntervalSince(handoff.date) <= lifetime
        else { return nil }
        return handoff
    }
}

/// When the Finder last had the menu extension running.
///
/// The switch in System Settings says whether the menu is allowed, not
/// whether the Finder actually loaded it: an extension that failed to start
/// stays switched on and absent. So the extension notes the time whenever it
/// starts or builds a menu, and the app compares that with when the Finder
/// itself last started.
public nonisolated enum FinderMenuHeartbeat {
    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var last: Date?

        func reserve(always: Bool, now: Date) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if !always, let last, now.timeIntervalSince(last) < 60 { return false }
            last = now
            return true
        }
    }

    private static let state = State()
    private static let writeQueue = DispatchQueue(
        label: "com.lahloh.7zzUI.finder-heartbeat", qos: .utility)

    private static var file: URL? {
        FinderHandoff.directory?.deletingLastPathComponent().appending(component: "Finder Menu Heartbeat")
    }

    /// `always` on start: a Finder relaunched within the minute must still
    /// find a beat newer than itself.
    public static func beat(always: Bool = false, now: Date = .now) {
        guard let file else { return }
        // A right-click should not mean a disk read or write every time.
        guard state.reserve(always: always, now: now) else { return }
        writeQueue.async {
            try? FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try? Data().write(to: file)
            try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        }
    }

    /// What reached the disk, since the reader is another process.
    public static var lastBeat: Date? {
        guard let file else { return nil }
        return (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// Waits until a beat that was asked for is written. Tests only.
    public static func waitForPendingWrite() {
        writeQueue.sync {}
    }
}
