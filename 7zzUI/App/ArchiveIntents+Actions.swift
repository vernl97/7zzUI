import AppIntents
import Foundation
import SevenZipKit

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
