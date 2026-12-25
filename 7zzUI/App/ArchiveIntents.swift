//
//  ArchiveIntents.swift
//  7zzUI
//
//  Shortcuts actions: extract, compress and test an archive without a window.
//

import AppIntents
import Foundation
import SevenZipCore
import SevenZipKit

// MARK: - Format

/// The formats a shortcut may ask for, named as the engine names them:
/// `Archive.create(format:)` takes these strings, and they are exactly the
/// writable formats Shortcuts offers.
///
/// `nonisolated` because the project defaults declarations to `MainActor`
/// while `AppEnum`'s static requirements are not isolated.
nonisolated enum ArchiveIntentFormat: String, AppEnum {
    case sevenZip = "7z"
    case zip = "zip"
    case tar = "tar"

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Archive Format")
    }

    static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
        [
            .sevenZip: DisplayRepresentation(title: "7z"),
            .zip: DisplayRepresentation(title: "Zip Archive"),
            .tar: DisplayRepresentation(title: "Tar Archive"),
        ]
    }

    /// The extension the output file takes; for these three it is the raw value.
    var fileExtension: String { rawValue }
}

// MARK: - Temporary files

/// One temporary directory per run.
///
/// These intents never write where the user can see: an extraction result is
/// handed back as intent files, and a new archive is built from copies. That
/// keeps the sandbox out of it and leaves the user's folders untouched when a
/// shortcut is cancelled halfway.
nonisolated enum IntentScratch {
    static var root: URL {
        FileManager.default.temporaryDirectory.appending(component: "Intents", directoryHint: .isDirectory)
    }

    /// Runs `work` in a directory of its own, which a run that throws takes
    /// with it. After a run that returns, it holds the result Shortcuts has
    /// yet to read, and stays until `sweep`.
    static func run<T: Sendable>(_ work: (URL) async throws -> T) async throws -> T {
        let scratch = try directory()
        do {
            return try await work(scratch)
        } catch {
            try? FileManager.default.removeItem(at: scratch)
            throw error
        }
    }

    /// Deletes what earlier runs handed over. Nothing says when a shortcut is
    /// done with a result, so each gets a day.
    static func sweep(in root: URL = root, olderThan age: TimeInterval = 24 * 60 * 60) {
        let limit = Date.now.addingTimeInterval(-age)
        let runs =
            (try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.creationDateKey])) ?? []
        for run in runs {
            guard let created = try? run.resourceValues(forKeys: [.creationDateKey]).creationDate,
                created < limit
            else { continue }
            try? FileManager.default.removeItem(at: run)
        }
    }

    private static func directory() throws -> URL {
        let url =
            root
            .appending(component: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Copies `file` into `directory` under a free name and returns where it
    /// landed. The engine needs a path, and `IntentFile.data` is empty for a
    /// file Shortcuts handed over by URL — hence the copy rather than a write.
    static func copy(_ file: IntentFile, into directory: URL) throws -> URL {
        let name = file.filename.isEmpty ? "Archive" : file.filename
        let url = ArchiveNaming.unique(directory.appending(component: name))
        if let source = file.fileURL,
            FileManager.default.fileExists(atPath: source.path(percentEncoded: false))
        {
            try FileManager.default.copyItem(at: source, to: url)
        } else {
            try file.data.write(to: url, options: .atomic)
        }
        return url
    }

    /// The archive itself when Shortcuts handed over a file that can be read
    /// where it is: only looked at, it needs no copy, which for a large one is
    /// as much again on disk. Otherwise a copy in `directory`.
    static func source(for archive: IntentFile, in directory: URL) throws -> URL {
        if let url = archive.fileURL, !ArchiveNaming.isDirectory(url),
            FileManager.default.isReadableFile(atPath: url.path(percentEncoded: false))
        {
            return url
        }
        return try copy(archive, into: directory)
    }

    /// Unpacks `archive` into a folder of its own inside `scratch`, passing on
    /// its quarantine when asked. Read from the file Shortcuts handed over:
    /// the scratch copy may carry only the sandbox's own attribute.
    static func extract(
        _ archive: IntentFile, in scratch: URL, inheritsQuarantine: Bool, threadLimit: Int?
    ) async throws -> URL {
        // In a folder of its own, and gone once read: only the files it held
        // are the result.
        let sources = scratch.appending(component: "Source", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sources) }
        let source = try source(for: archive, in: sources)
        let opened = try await Archive.open(source)
        let destination = scratch.appending(component: "Extracted", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let quarantine =
            inheritsQuarantine
            ? archive.fileURL.flatMap(Quarantine.properties(of:))
                .map { ExtractionQuarantine.whole($0, at: destination) } : nil
        _ = try await ExtractionQuarantine.stamping(quarantine) {
            try await opened.extract(to: destination, threadLimit: threadLimit)
        }
        return destination
    }

    /// Whether every entry of `archive` decodes. Damage is an answer; anything
    /// else that goes wrong, a password for one, is an error.
    static func isIntact(_ archive: URL, threadLimit: Int?) async throws -> Bool {
        do {
            // A run that reaches the end still reports entries it could not decode.
            return try await Archive.open(archive).test(threadLimit: threadLimit).entryErrors.isEmpty
        } catch  where error.sevenZipCode == .damaged {
            return false
        }
    }

    /// Every regular file under `directory`, in a stable order, so a shortcut
    /// sees the same list on every run.
    static func files(in directory: URL) -> [URL] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey]
        guard
            let walker = FileManager.default.enumerator(
                at: directory,
                includingPropertiesForKeys: Array(keys))
        else { return [] }
        var files: [URL] = []
        for case let url as URL in walker
        where (try? url.resourceValues(forKeys: keys))?.isRegularFile == true {
            files.append(url)
        }
        return files.sorted { $0.path(percentEncoded: false) < $1.path(percentEncoded: false) }
    }

    /// Wraps a result so Shortcuts may still read it once `perform` has
    /// returned. The default would delete the temp file at that moment, which
    /// is exactly when the next action in the shortcut wants to open it.
    static func handedOver(_ url: URL) -> IntentFile {
        var file = IntentFile(fileURL: url)
        file.removedOnCompletion = false
        return file
    }
}

// MARK: - Preferences

/// The few preferences an intent goes by, read off the main actor. Building
/// a whole `Preferences` for each decoded, checked and saved everything else.
nonisolated struct IntentPreferences {
    let threadLimit: Int?
    let exclusions: [String]
    let inheritsQuarantine: Bool

    init(defaults: UserDefaults = .standard) {
        defaults.register(defaults: Preferences.registeredDefaults)
        threadLimit = Preferences.validatedThreadLimit(defaults.integer(forKey: "MaxThreadsPerOperation"))
        exclusions =
            defaults.bool(forKey: "ExcludesSystemFiles")
            ? defaults.stringArray(forKey: "ExcludedNames") ?? Preferences.defaultExcludedNames : []
        inheritsQuarantine = defaults.bool(forKey: "InheritsQuarantineFromDownloads")
    }
}
