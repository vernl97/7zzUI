//
//  JobQueue+Compression.swift
//  7zzUI
//
//  Compressing files and folders into a new archive.
//

import AppKit
import Foundation
import Observation
import SevenZipCore
import SevenZipKit

extension JobQueue {
    // MARK: - Compression

    func compress(
        _ request: CompressionRequest,
        for job: Job
    ) async throws -> (ArchiveOutcome, URL) {
        try await withSecurityScopedAccess(to: request.sources, scope: securityScope) {
            try await performCompression(request, for: job)
        }
    }

    private func performCompression(
        _ request: CompressionRequest,
        for job: Job
    ) async throws -> (ArchiveOutcome, URL) {
        var output = request.output
        let folder = output.deletingLastPathComponent()
        if !(await FolderAccess.shared.prepare(folder)) {
            job.note = String(localized: "Waiting for a destination")
            guard
                let chosen = await interaction?.askWritableFolder(
                    message: String(localized: "Choose where to put \(output.lastPathComponent)."),
                    suggesting: folder)
            else { throw CancellationError() }
            output = chosen.appending(component: output.lastPathComponent)
            job.note = nil
        }
        job.destinationFolder = output.deletingLastPathComponent()

        // `create` refuses to write over an existing file, which is the right
        // default for the engine and the wrong one for a queue: two jobs may
        // have picked the same name minutes apart. A replace the person
        // confirmed is built beside the old file and swapped in only once it
        // is whole, so a failed or cancelled job leaves the old archive alone.
        // Split output never lands on the chosen name itself, so it always
        // steps aside.
        let destination = output
        let replaces =
            request.replacesExisting && request.volumeSize == 0 && output == request.output
        let destinationExists = replaces ? await Self.fileExists(output) : false
        let replacing = replaces && destinationExists
        var reserved: [String] = []
        if replacing {
            output = output.deletingLastPathComponent()
                .appending(component: ".7zzUI-\(UUID().uuidString)-\(output.lastPathComponent)")
        } else {
            let wanted = output
            let splits = request.volumeSize > 0
            (output, reserved) = await reserveDestination { isReserved in
                let free = ArchiveNaming.unique(wanted, splitIntoVolumes: splits, isReserved: isReserved)
                return (free, splits ? [free, free.appendingPathExtension("001")] : [free])
            }
        }
        defer { releaseDestinations(reserved) }
        let outcome: ArchiveOutcome
        do {
            outcome = try await build(request, at: output, for: job)
            if replacing {
                let built = output
                try await Task.detached(priority: .userInitiated) {
                    _ = try FileManager.default.replaceItemAt(destination, withItemAt: built)
                }.value
            }
        } catch {
            // Waited for: the app may quit as soon as the job has ended, and
            // nothing would clear the half-built file from the folder.
            if replacing {
                let doomed = output
                await Task.detached { try? FileManager.default.removeItem(at: doomed) }.value
            }
            throw error
        }
        let finalURL: URL
        if replacing {
            finalURL = destination
        } else if request.volumeSize > 0 {
            // Split output is `name.7z.001`, `.002`…; the first volume is what
            // to show, and what opens the set.
            let first = output.appendingPathExtension("001")
            finalURL = (await Self.fileExists(first)) ? first : output
        } else {
            finalURL = output
        }
        // Keyed to the name the person will open later — the replaced file, or
        // the set's first volume — never the temporary name it was built under.
        if request.remembersPassword, let password = request.password,
            preferences.offersKeychain
        {
            await PasswordStore.store(password, for: finalURL)
        }
        return (outcome, finalURL)
    }

    private func build(
        _ request: CompressionRequest, at output: URL, for job: Job
    ) async throws -> ArchiveOutcome {
        // A source macOS will not let us read at all — the Photos library is
        // the usual one, behind its own privacy switch — would go in as an
        // empty folder. Leave it out, and say so.
        // Probing opens files and lists folders: off the main actor.
        let candidates = request.sources
        let (sources, unreadable) = await Task.detached { Self.partitionReadable(candidates) }.value
        guard !sources.isEmpty else { throw unreadable[0] }

        return try await Archive.create(
            at: output,
            from: sources,
            format: request.formatName,
            level: request.profile.compressionLevel,
            password: request.password,
            zipEncryption: request.zipEncryption,
            encryptsHeader: request.encryptsHeader,
            volumeSize: request.volumeSize,
            methodProperties: request.profile.methodProperties,
            threadLimit: threadLimitForOperation(),
            qos: job.operationQoS,
            excluding: request.excludedNames,
            storesSymbolicLinks: request.storesSymbolicLinks,
            storesHardLinks: request.storesHardLinks,
            pauseGate: job.pauseGate,
            onProgress: progressSink(job)
        )
        .adding(entryErrors: unreadable)
    }

    private nonisolated static func fileExists(_ url: URL) async -> Bool {
        await Task.detached(priority: .utility) {
            FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
        }.value
    }

    /// Which sources can be read, and an error for each one that cannot.
    ///
    /// Only the sources themselves are tried: one listing per folder, not a
    /// second walk of the tree. A folder deeper down that cannot be read is
    /// left to the engine, which skips what it cannot open and reports it.
    nonisolated static func partitionReadable(_ sources: [URL]) -> ([URL], [NSError]) {
        var readable: [URL] = []
        var unreadable: [NSError] = []
        for source in sources {
            if canRead(source) {
                readable.append(source)
            } else {
                unreadable.append(
                    NSError(
                        domain: SZKErrorDomain, code: SZKError.Code.unreadable.rawValue,
                        userInfo: [
                            NSFilePathErrorKey: source.path(percentEncoded: false),
                            NSDebugDescriptionErrorKey: "not readable by this app",
                        ]))
            }
        }
        return (readable, unreadable)
    }

    private nonisolated static func canRead(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        // A link is stored as a link: what it points to is not ours to read.
        if values?.isSymbolicLink == true { return true }
        if values?.isDirectory == true {
            return (try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) != nil
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        try? handle.close()
        return true
    }
}
