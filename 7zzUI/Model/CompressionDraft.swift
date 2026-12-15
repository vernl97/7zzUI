//
//  CompressionDraft.swift
//  7zzUI
//
//  What the compress panel edits, and the request it turns into.
//

import Foundation
import Observation
import SevenZipKit

/// What the compress sheet edits.
@MainActor @Observable
final class CompressionDraft: Identifiable {
    let id = UUID()
    let sources: [URL]

    var formatName: String {
        didSet { profile.format = formatName }
    }
    /// The profile the settings came from, and the settings themselves —
    /// which the Advanced section may have moved away from it.
    private(set) var profileID: UUID
    var profile: CompressionProfile
    var output: URL {
        didSet {
            if output.deletingLastPathComponent() != oldValue.deletingLastPathComponent() {
                refreshPermission()
            }
        }
    }
    var password = ""
    /// Saves the password to the Keychain once the archive is built.
    var rememberPassword = false
    var encryptsHeader = false
    /// Bytes per volume; 0 for one file.
    var volumeSize: UInt64 = 0
    /// Set when the save panel confirmed replacing the file at `output`.
    var replacesExisting = false

    let preferences: Preferences

    init(sources: [URL], preferences: Preferences) {
        self.sources = sources
        self.preferences = preferences
        var profile = preferences.profile(withID: preferences.profileID)
        profileID = profile.id

        let folder =
            ArchiveNaming.commonParent(of: sources)
            ?? URL.downloadsDirectory
        let name = ArchiveNaming.suggestedArchiveName(for: sources)
        let candidates = Self.formats(for: sources)
        let chosen =
            candidates.contains(preferences.defaultFormat)
            ? preferences.defaultFormat
            : (candidates.first ?? "7z")
        formatName = chosen
        profile.format = chosen
        self.profile = profile
        output = ArchiveNaming.unique(
            folder.appending(component: "\(name).\(Self.fileExtension(for: chosen))"))
        refreshPermission()
    }

    // MARK: Profiles

    /// Starts over from `id`'s settings. A saved profile carries its own
    /// format, which then becomes the draft's — when this selection can
    /// take it.
    func choose(_ id: UUID) {
        let chosen = preferences.profile(withID: id)
        profileID = chosen.id
        let format = chosen.isBuiltIn ? formatName : chosen.format
        profile = chosen
        if availableFormats.contains(format), format != formatName {
            formatName = format
            formatChanged()
        }
        profile.format = formatName
    }

    /// Whether the settings still match the profile they started from.
    var isModified: Bool {
        var base = preferences.profile(withID: profileID)
        base.format = formatName
        return base != profile
    }

    func saveProfile(named name: String) {
        let saved = preferences.save(profile, as: name)
        profileID = saved.id
        profile = saved
    }

    var memory: MemoryEstimate? { MemoryEstimate(profile) }

    /// Methods this format can use; empty when it has only one.
    var availableMethods: [CompressionMethod] { CompressionMethod.offered(for: formatName) }

    /// The method the advanced picker edits, falling back to the first
    /// offered one. Changing it resets the dictionary: sizes do not carry
    /// over between LZMA and PPMd.
    var selectedMethod: CompressionMethod {
        get { profile.effectiveMethod ?? availableMethods[0] }
        set {
            if newValue != profile.effectiveMethod { profile.dictionary = nil }
            profile.method = newValue
        }
    }

    /// The writable formats that make sense for this selection.
    ///
    /// `gzip`, `bzip2` and `xz` hold exactly one file — the engine answers
    /// `SZKErrorUnsupported` for a folder — so they are only offered when the
    /// selection is a single file.
    static func formats(for sources: [URL]) -> [String] {
        let singleFile = sources.count == 1 && !ArchiveNaming.isDirectory(sources[0])
        let singleMemberOnly: Set<String> = ["gzip", "bzip2", "xz"]
        let order = ["7z", "zip", "tar", "gzip", "bzip2", "xz", "wim"]
        return SevenZip.writableFormats
            .map(\.name)
            .filter { singleFile || !singleMemberOnly.contains($0) }
            .sorted { (order.firstIndex(of: $0) ?? .max) < (order.firstIndex(of: $1) ?? .max) }
    }

    var availableFormats: [String] { Self.formats(for: sources) }

    /// Only 7z and zip take a password; only 7z can also hide the entry list.
    var supportsPassword: Bool { formatName == "7z" || formatName == "zip" }
    var supportsHeaderEncryption: Bool { formatName == "7z" }

    static func fileExtension(for formatName: String) -> String {
        switch formatName {
        case "gzip": "gz"
        case "bzip2": "bz2"
        default: formatName
        }
    }

    /// Keeps the output name in step with the chosen format.
    func formatChanged() {
        let stem = ArchiveNaming.stem(of: output)
        output = ArchiveNaming.unique(
            output.deletingLastPathComponent()
                .appending(component: "\(stem).\(Self.fileExtension(for: formatName))"))
        if !supportsPassword {
            password = ""
            rememberPassword = false
        }
        if !supportsHeaderEncryption { encryptsHeader = false }
        // A method one format has and the next does not falls back to the
        // new format's default, as does its dictionary.
        if let method = profile.method, !availableMethods.contains(method) {
            profile.method = nil
            profile.dictionary = nil
        }
        if formatName != "7z" { profile.solid = .automatic }
    }

    /// Whether the job will have to stop and ask before it can write here.
    /// Saying so in the sheet is better than a panel appearing later.
    ///
    /// Stored, not computed: the check touches the disk, and the sheet's body
    /// runs on every keystroke. It is redone only when the folder changes.
    private(set) var needsPermission = false
    @ObservationIgnored private var permissionCheck: Task<Void, Never>?

    private func refreshPermission() {
        permissionCheck?.cancel()
        let folder = output.deletingLastPathComponent()
        permissionCheck = Task {
            let allowed = await FolderAccess.shared.prepareOffMain(folder)
            guard !Task.isCancelled else { return }
            needsPermission = !allowed
        }
    }

    var request: CompressionRequest {
        CompressionRequest(
            sources: sources,
            output: output,
            formatName: formatName,
            profile: profile,
            password: password.isEmpty ? nil : password,
            remembersPassword: rememberPassword && supportsPassword && !password.isEmpty,
            encryptsHeader: encryptsHeader && supportsHeaderEncryption,
            volumeSize: volumeSize,
            excludedNames: preferences.creationExclusions,
            storesSymbolicLinks: preferences.storesSymbolicLinks,
            storesHardLinks: preferences.storesHardLinks,
            replacesExisting: replacesExisting)
    }
}
