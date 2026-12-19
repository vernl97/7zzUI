//
//  ArchiveIntents.swift
//  7zzUI
//
//  Shortcuts actions: extract, compress and test an archive without a window.
//

import AppIntents
import Foundation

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
        let source = try copy(archive, into: sources)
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

/// The persisted app preferences are main-actor state; intents run off it.
nonisolated enum IntentPreferences {
    @MainActor
    static func threadLimit() -> Int? {
        Preferences().maxThreadsPerOperation
    }

    @MainActor
    static func inheritsQuarantine() -> Bool {
        Preferences().inheritsQuarantineFromDownloads
    }
}

// MARK: - Extract

/// One isolation note, true of all three intents here: the project defaults
/// declarations to `MainActor`, while `AppIntent`'s `title`, `openAppWhenRun`
/// and `perform` requirements are not isolated, so each is marked
/// `nonisolated`. The struct itself cannot be: `nonisolated` may not be
/// applied to a mutable stored property, and `@Parameter` requires one.
struct ExtractArchiveIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "Extract Archive"
    /// Nothing to show: the work is the engine's, and the files are the result.
    nonisolated static let openAppWhenRun = false

    @Parameter(title: "Archive")
    var archive: IntentFile

    nonisolated func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let archive = archive
        let inheritsQuarantine = await IntentPreferences.inheritsQuarantine()
        let threadLimit = await IntentPreferences.threadLimit()
        let destination = try await IntentScratch.run { scratch in
            try await IntentScratch.extract(
                archive, in: scratch,
                inheritsQuarantine: inheritsQuarantine, threadLimit: threadLimit)
        }

        // An archive of nothing but empty folders still has to hand something
        // back, so that case returns the folder itself.
        let extracted = IntentScratch.files(in: destination)
        let results = extracted.isEmpty ? [destination] : extracted
        return .result(value: results.map(IntentScratch.handedOver))
    }
}

// MARK: - Compress

struct CompressFilesIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "Compress Files"
    nonisolated static let openAppWhenRun = false

    @Parameter(title: "Files")
    var files: [IntentFile]

    @Parameter(title: "Format", default: .sevenZip)
    var format: ArchiveIntentFormat

    nonisolated func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let (files, format) = (files, format)
        guard !files.isEmpty else { throw ArchiveIntentError.nothingToCompress }

        let threadLimit = await IntentPreferences.threadLimit()
        let output = try await IntentScratch.run { scratch in
            // A staging folder keeps relative paths meaningful: `create` stores
            // each source relative to its parent, so the copies named after the
            // originals produce the same archive a Finder drop would.
            let staging = scratch.appending(component: "Sources", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: staging) }
            let sources = try files.map { try IntentScratch.copy($0, into: staging) }

            let name = ArchiveNaming.suggestedArchiveName(for: sources)
            let output = scratch.appending(component: "\(name).\(format.fileExtension)")
            try await Archive.create(
                at: output, from: sources, format: format.rawValue, threadLimit: threadLimit)
            return output
        }

        return .result(value: IntentScratch.handedOver(output))
    }
}

// MARK: - Test

struct TestArchiveIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "Test Archive"
    nonisolated static let openAppWhenRun = false

    @Parameter(title: "Archive")
    var archive: IntentFile

    nonisolated func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let archive = archive
        let threadLimit = await IntentPreferences.threadLimit()
        let isHealthy = try await IntentScratch.run { scratch in
            // Nothing is handed over, so nothing has to stay.
            defer { try? FileManager.default.removeItem(at: scratch) }
            let opened = try await Archive.open(IntentScratch.copy(archive, into: scratch))
            // A run that reaches the end still reports entries it could not decode.
            return try await opened.test(threadLimit: threadLimit).entryErrors.isEmpty
        }
        return .result(
            value: isHealthy,
            dialog: isHealthy
                ? IntentDialog("The archive is intact.")
                : IntentDialog("The archive is damaged."))
    }
}

// MARK: - Errors

nonisolated enum ArchiveIntentError: LocalizedError {
    case nothingToCompress

    var errorDescription: String? {
        switch self {
        case .nothingToCompress: String(localized: "There are no files to compress.")
        }
    }
}

// MARK: - Shortcuts

/// What Siri and the Shortcuts app offer without the user building anything.
nonisolated struct SevenZzUIShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ExtractArchiveIntent(),
            phrases: [
                "Extract an archive with \(.applicationName)",
                "Unpack an archive with \(.applicationName)",
            ],
            shortTitle: "Extract Archive",
            systemImageName: "archivebox")
        AppShortcut(
            intent: CompressFilesIntent(),
            phrases: ["Compress files with \(.applicationName)"],
            shortTitle: "Compress Files",
            systemImageName: "archivebox.fill")
        AppShortcut(
            intent: TestArchiveIntent(),
            phrases: ["Test an archive with \(.applicationName)"],
            shortTitle: "Test Archive",
            systemImageName: "checkmark.seal")
    }
}
