//
//  JobQueue+Extraction.swift
//  7zzUI
//
//  Extracting archives and the entries a browser picked.
//

import AppKit
import Foundation
import Observation
import SevenZipCore
import SevenZipKit

extension JobQueue {
    // MARK: - Extraction

    func extract(
        _ archiveURL: URL, placement: ExtractPlacement = .preference,
        for job: Job
    ) async throws -> (ArchiveOutcome, URL) {
        try await withSecurityScopedAccess(to: [archiveURL], scope: securityScope) {
            try await performExtraction(archiveURL, placement: placement, for: job)
        }
    }

    private func performExtraction(
        _ archiveURL: URL, placement: ExtractPlacement,
        for job: Job
    ) async throws -> (ArchiveOutcome, URL) {
        let archiveQuarantine =
            preferences.inheritsQuarantineFromDownloads
            ? await Task.detached(priority: .utility) {
                Quarantine.properties(of: archiveURL)
            }.value : nil

        var password = preferences.offersKeychain ? await PasswordStore.load(for: archiveURL) : nil
        let loaded = password
        var remember = false

        // Opening is itself a password step: a 7z with an encrypted header
        // will not even list its entries without one.
        var archive: Archive
        while true {
            do {
                archive = try await Archive.open(
                    archiveURL, password: provider(password), qos: job.operationQoS)
                break
            } catch  where error.isPasswordProblem {
                guard
                    let answer = await askPassword(
                        for: archiveURL, job: job,
                        incorrect: password != nil)
                else { throw CancellationError() }
                password = answer.password
                remember = answer.remember
            }
        }

        let base = try await destinationFolder(for: archiveURL, placement: placement, job: job)
        job.destinationFolder = base
        // "Extract to Folder" is the one placement that never shares the
        // folder: even a lone top-level entry goes inside its own.
        let target = ArchiveNaming.extractionTarget(
            entries: archive.entries,
            archive: archiveURL,
            in: base,
            alwaysIntoSubfolder: placement == .besideInFolder
                || preferences.alwaysExtractsIntoSubfolder,
            isReserved: { self.isDestinationReserved($0) })
        let reserved = reserveExtractionTarget(target, base: base)
        defer { releaseDestinations(reserved) }

        // Ask before starting rather than partway through. Encrypted entries
        // usually sit behind unencrypted ones, and discovering the password
        // problem after writing half the archive is a worse place to be.
        if password == nil,
            archive.hasEncryptedHeader || archive.hasEncryptedEntries
        {
            guard let answer = await askPassword(for: archiveURL, job: job, incorrect: false)
            else { throw CancellationError() }
            password = answer.password
            remember = answer.remember
        }

        let quarantine = archiveQuarantine.map { ExtractionQuarantine.whole($0, at: target.result) }
        var retrying = false
        while true {
            do {
                let outcome = try await ExtractionQuarantine.stamping(quarantine) {
                    try await archive.extract(
                        to: target.destination,
                        // A retry replaces what the failed attempt already wrote.
                        // With the usual "keep both" policy it would instead leave
                        // a shadow copy of every entry extracted before the
                        // password went wrong.
                        overwrite: retrying ? .overwrite : preferences.overwritePolicy,
                        threadLimit: threadLimitForOperation(),
                        qos: job.operationQoS,
                        password: provider(password),
                        pauseGate: job.pauseGate,
                        onProgress: progressSink(job))
                }
                await settleKeychain(
                    worked: password, remember: remember, loaded: loaded, for: archiveURL)
                // While the security scope is still open: the archive is the
                // resource, and moving it after `defer` ran may be denied.
                if trashesSourceArchive(after: outcome, of: archive.entries.count { !$0.isDirectory }) {
                    await trashSourceArchiveIfPresent(
                        archiveURL, volumes: archive.additionalVolumeURLs)
                }
                return (outcome, target.result)
            } catch  where error.isPasswordProblem {
                // Only "incorrect" when a password was actually tried: an
                // archive without encrypted headers fails the first time
                // with none, and that is a plain request.
                guard let answer = await askPassword(for: archiveURL, job: job, incorrect: password != nil)
                else { throw CancellationError() }
                password = answer.password
                remember = answer.remember
                retrying = true
                job.restartMeasurement()
            }
        }
    }

    /// Whether the archive an extraction just read should now go to the Trash.
    /// Only a clean run counts: an entry that failed may be the only copy of
    /// something the archive still holds, and moving the archive away would
    /// take that with it. So does one left out because the folder already had
    /// a file of that name: "Skip" is no failure, and the engine does not say.
    func trashesSourceArchive(after outcome: ArchiveOutcome, of fileCount: Int) -> Bool {
        guard preferences.trashesArchiveAfterExtracting, outcome.entryErrors.isEmpty else { return false }
        return preferences.overwritePolicy != .skip || outcome.files >= UInt64(fileCount)
    }

    /// One job at a time per archive, so two jobs finishing an extraction of
    /// the same archive cannot both move it. The filesystem work runs off the
    /// main actor and is awaited, so the job does not count as finished until
    /// the archive has left.
    ///
    /// A split archive goes as the set it is: without its first volume the
    /// rest is neither an archive nor anything the person can use.
    func trashSourceArchiveIfPresent(_ archiveURL: URL, volumes: [URL] = []) async {
        let key = archiveURL.standardizedFileURL.path(percentEncoded: false)
        guard trashingArchives.insert(key).inserted else { return }
        defer { trashingArchives.remove(key) }
        let trash = trashItem
        await Task.detached(priority: .userInitiated) {
            for url in [archiveURL] + volumes
            where FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
                // The first volume is the one later runs open: if it has to
                // stay, so does everything it needs.
                do { try trash(url) } catch { return }
            }
        }.value
    }

    /// Entries a browser picked, from the archive it already has open. No
    /// opening and no destination policy: the browser asked where.
    func extract(
        _ selection: EntrySelection,
        for job: Job
    ) async throws -> (ArchiveOutcome, URL) {
        guard let archive = selection.archive else { throw CancellationError() }
        var folder = selection.destination
        if !(await FolderAccess.shared.prepare(folder)) {
            job.note = String(localized: "Waiting for a destination")
            guard
                let chosen = await interaction?.askWritableFolder(
                    message: String(
                        localized:
                            "7zzUI needs permission to write into “\(folder.lastPathComponent)”. Choose it, or pick somewhere else."
                    ),
                    suggesting: folder)
            else { throw CancellationError() }
            folder = chosen
            job.note = nil
        }
        job.destinationFolder = folder

        // A selection goes straight into the folder, the way a file dragged
        // out of a window would. The whole archive is a drop by another name,
        // and gets a drop's destination.
        let target: ArchiveNaming.ExtractionTarget =
            selection.indexes == nil
            ? ArchiveNaming.extractionTarget(
                entries: archive.entries,
                archive: URL(filePath: selection.archiveName),
                in: folder,
                alwaysIntoSubfolder: preferences.alwaysExtractsIntoSubfolder,
                isReserved: { self.isDestinationReserved($0) })
            : .init(destination: folder, result: folder)
        let reserved = reserveExtractionTarget(target, base: folder)
        defer { releaseDestinations(reserved) }

        let quarantine: ExtractionQuarantine?
        if preferences.inheritsQuarantineFromDownloads, let value = selection.archiveQuarantine {
            if let indexes = selection.indexes {
                let policy = preferences.overwritePolicy
                let destination = target.destination
                quarantine = await Task.detached(priority: .utility) {
                    ExtractionQuarantine.selection(
                        value,
                        destination: destination,
                        relativePaths: ArchiveNaming.selectionRelativePaths(
                            entries: archive.entries, indexes: indexes),
                        policy: policy)
                }.value
            } else {
                quarantine = .whole(value, at: target.result)
            }
        } else {
            quarantine = nil
        }

        var password = selection.password
        var remember = false
        var retrying = false
        while true {
            do {
                let outcome = try await ExtractionQuarantine.stamping(quarantine) {
                    try await archive.extract(
                        selection.indexes,
                        to: target.destination,
                        relativeToCommonParent: selection.indexes != nil,
                        // Replacing the failed attempt's files is only safe when
                        // the destination is the job's own new folder. A selection
                        // goes into a folder that already existed, where a
                        // same-named file belongs to the person, so the retry
                        // keeps their overwrite policy.
                        overwrite: retrying && selection.indexes == nil
                            ? .overwrite : preferences.overwritePolicy,
                        threadLimit: threadLimitForOperation(),
                        qos: job.operationQoS,
                        password: provider(password),
                        pauseGate: job.pauseGate,
                        onProgress: progressSink(job))
                }
                // Keyed to the archive's real path: the name alone resolved
                // against nothing, so a saved password was never found again.
                if remember, let password, let keychainURL = selection.keychainURL {
                    await PasswordStore.store(password, for: keychainURL)
                }
                return (outcome, target.result)
            } catch  where error.isPasswordProblem {
                guard
                    let answer = await askPassword(
                        for: selection.keychainURL ?? URL(filePath: selection.archiveName),
                        job: job, incorrect: password != nil,
                        offersKeychain: selection.keychainURL != nil)
                else { throw CancellationError() }
                password = answer.password
                remember = answer.remember
                retrying = true
                job.restartMeasurement()
            }
        }
    }
}
