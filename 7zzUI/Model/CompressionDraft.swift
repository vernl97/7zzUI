//
//  CompressionDraft.swift
//  7zzUI
//
//  What the compress panel edits, and the request it turns into.
//

import Foundation
import Observation
import SevenZipCore
import SevenZipKit

/// What the compress sheet edits.
@MainActor @Observable
final class CompressionDraft: Identifiable {
    let id = UUID()
    let sources: [URL]
    /// Computed once: the selection cannot change while the sheet is open,
    /// and asking on every body evaluation did a synchronous stat.
    let availableFormats: [String]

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
    /// Typed a second time, unless the first can be read on screen: a slip in
    /// a hidden password locks the archive for good.
    var passwordConfirmation = ""
    var showsPassword = false
    var zipEncryption: ZipEncryption = .aes256
    /// Saves the password to the Keychain once the archive is built.
    var rememberPassword = false
    var encryptsHeader = false
    /// Bytes per volume; 0 for one file.
    var volumeSize: UInt64 = 0
    /// What was typed as a volume size is not one.
    var hasInvalidVolumeSize = false
    /// Set when the save panel confirmed replacing the file at `output`.
    var replacesExisting = false

    let preferences: Preferences
    /// The file name last proposed, to tell one the person typed from ours.
    private var proposedName: String

    /// What a draft starts from that takes a look at the disk to know.
    private struct Start: Sendable {
        let formats: [String]
        let format: String
        let output: URL
    }

    /// A draft for `sources`, in `format` if they can take it and otherwise in
    /// the format used last. The disk is looked at off the main actor: the
    /// selection may be on a share that is slow to answer.
    static func make(sources: [URL], preferences: Preferences, format: String? = nil) async -> CompressionDraft {
        let wanted = [format, preferences.defaultFormat].compactMap(\.self)
        let start = await Task.detached(priority: .userInitiated) {
            let formats = formats(for: sources)
            let format = wanted.first(where: formats.contains) ?? formats.first ?? "7z"
            let folder = ArchiveNaming.commonParent(of: sources) ?? URL.downloadsDirectory
            let output = ArchiveNaming.unique(
                folder.appending(component: defaultFileName(for: sources, format: format)))
            return Start(formats: formats, format: format, output: output)
        }.value
        return CompressionDraft(sources: sources, preferences: preferences, start: start)
    }

    private init(sources: [URL], preferences: Preferences, start: Start) {
        self.sources = sources
        self.preferences = preferences
        var profile = preferences.profile(withID: preferences.profileID)
        profileID = profile.id
        availableFormats = start.formats
        formatName = start.format
        profile.format = start.format
        self.profile = profile
        proposedName = start.output.lastPathComponent
        output = start.output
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
        // `tar` and `wim` have none, and a picker on its way out may still ask.
        get { profile.effectiveMethod ?? availableMethods.first ?? .copy }
        set {
            if newValue != profile.effectiveMethod { profile.dictionary = nil }
            profile.method = newValue
        }
    }

    private nonisolated static let singleMemberFormats: Set<String> = ["gzip", "bzip2", "xz"]

    /// The writable formats that make sense for this selection.
    ///
    /// `gzip`, `bzip2` and `xz` hold exactly one file — the engine answers
    /// `SZKErrorUnsupported` for a folder — so they are only offered when the
    /// selection is a single file.
    nonisolated static func formats(for sources: [URL]) -> [String] {
        let singleFile = sources.count == 1 && !ArchiveNaming.isDirectory(sources[0])
        let order = ["7z", "zip", "tar", "gzip", "bzip2", "xz", "wim"]
        return SevenZip.writableFormats
            .map(\.name)
            .filter { singleFile || !singleMemberFormats.contains($0) }
            .sorted { (order.firstIndex(of: $0) ?? .max) < (order.firstIndex(of: $1) ?? .max) }
    }

    /// Only 7z and zip take a password; only 7z can also hide the entry list.
    var supportsPassword: Bool { formatName == "7z" || formatName == "zip" }
    var supportsHeaderEncryption: Bool { formatName == "7z" }

    nonisolated static func fileExtension(for formatName: String) -> String {
        switch formatName {
        case "gzip": "gz"
        case "bzip2": "bz2"
        default: formatName
        }
    }

    /// What the archive is called until the person says otherwise.
    ///
    /// A format that packs one file keeps that file's whole name in front of
    /// its own extension: `site.tar` becomes `site.tar.gz`, which is how
    /// everything that unpacks one knows there is a tar inside.
    nonisolated static func defaultFileName(for sources: [URL], format: String) -> String {
        let name =
            singleMemberFormats.contains(format) && sources.count == 1
            ? sources[0].lastPathComponent
            : ArchiveNaming.suggestedArchiveName(for: sources)
        return "\(name).\(fileExtension(for: format))"
    }

    /// Keeps the output name in step with the chosen format: a typed name
    /// keeps its stem, an untouched one is proposed afresh — without the
    /// number that only the previous format's name needed. Should this one be
    /// taken as well, `naming` steps aside from it.
    func formatChanged() {
        let isProposed = output.lastPathComponent == proposedName
        let name =
            isProposed
            ? Self.defaultFileName(for: sources, format: formatName)
            : "\(ArchiveNaming.stem(of: output)).\(Self.fileExtension(for: formatName))"
        output = output.deletingLastPathComponent().appending(component: name)
        if isProposed { proposedName = name }
        findFreeName(isProposed: isProposed)
        if !supportsPassword {
            password = ""
            passwordConfirmation = ""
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

    /// Looking for a name that is not taken, after a change of format.
    @ObservationIgnored private(set) var naming: Task<Void, Never>?

    private func findFreeName(isProposed: Bool) {
        naming?.cancel()
        let wanted = output
        naming = Task {
            let free = await Task.detached(priority: .userInitiated) { ArchiveNaming.unique(wanted) }.value
            // Another name or folder since then is the person's own choice.
            guard !Task.isCancelled, free != wanted, output == wanted else { return }
            output = free
            if isProposed { proposedName = free.lastPathComponent }
        }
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
            let allowed = await FolderAccess.shared.prepare(folder)
            guard !Task.isCancelled else { return }
            needsPermission = !allowed
        }
    }

    // MARK: Leaving the panel

    /// `name` with the format's extension added when it has none the format
    /// goes by: `backup` becomes `backup.7z`, `book.epub` stays for a zip.
    func completedFileName(_ name: String) -> String {
        let known = SevenZip.format(named: formatName)?.fileExtensions ?? []
        let typed = (name as NSString).pathExtension.lowercased()
        if !typed.isEmpty, known.contains(where: { $0.lowercased() == typed }) { return name }
        var stem = Substring(name)
        while stem.hasSuffix("."), stem.count > 1 { stem.removeLast() }
        return "\(stem).\(Self.fileExtension(for: formatName))"
    }

    /// Takes the save panel's answer. The panel completes the name itself and
    /// then asks before replacing a file; should a bare name still arrive, the
    /// question was about another file, and a taken name steps aside instead.
    func accept(_ chosen: URL, exists: Bool) {
        // The answer stands, also over a file it replaces.
        naming?.cancel()
        let name = completedFileName(chosen.lastPathComponent)
        let isAsChosen = name == chosen.lastPathComponent
        output = isAsChosen ? chosen : chosen.deletingLastPathComponent().appending(component: name)
        replacesExisting = isAsChosen && exists
    }

    var passwordsDiffer: Bool {
        supportsPassword && !password.isEmpty && !showsPassword && passwordConfirmation != password
    }

    /// Why this cannot be compressed as it stands, or `nil` when it can.
    var problem: String? {
        if hasInvalidVolumeSize {
            return String(localized: "The volume size is not valid. Enter a size greater than zero.")
        }
        if passwordsDiffer {
            return String(localized: "The passwords do not match. Type the same password in both fields.")
        }
        if formatName == "zip", !Self.zipAccepts(password) {
            return SZKError(.passwordUnsupported).archiveDescription + "."
        }
        return nil
    }

    /// The zip format's own limits, as the engine applies them.
    static func zipAccepts(_ password: String) -> Bool {
        password.utf8.count <= 99 && password.utf8.allSatisfy { (0x20..<0x7F).contains($0) }
    }

    var request: CompressionRequest {
        CompressionRequest(
            sources: sources,
            output: output,
            formatName: formatName,
            profile: profile,
            password: password.isEmpty ? nil : password,
            zipEncryption: zipEncryption,
            remembersPassword: rememberPassword && supportsPassword && !password.isEmpty,
            encryptsHeader: encryptsHeader && supportsHeaderEncryption,
            volumeSize: volumeSize,
            excludedNames: preferences.creationExclusions,
            storesSymbolicLinks: preferences.storesSymbolicLinks,
            storesHardLinks: preferences.storesHardLinks,
            replacesExisting: replacesExisting)
    }
}
