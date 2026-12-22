//
//  JobQueue+Asking.swift
//  7zzUI
//
//  Asking a person for a password, and for a folder a job may write into.
//

import AppKit
import Foundation
import Observation
import SevenZipKit

extension JobQueue {
    // MARK: - Asking

    func destinationFolder(
        for archiveURL: URL, placement: ExtractPlacement,
        job: Job
    ) async throws -> URL {
        let suggestion: URL
        let policy: DestinationPolicy =
            switch placement {
            case .preference: preferences.destinationPolicy
            case .beside, .besideInFolder: .besideArchive
            case .ask: .ask
            }
        switch policy {
        case .besideArchive:
            suggestion = archiveURL.deletingLastPathComponent()
        case .fixedFolder:
            suggestion = preferences.fixedDestination ?? archiveURL.deletingLastPathComponent()
        case .ask:
            job.note = String(localized: "Waiting for a destination")
            defer { job.note = nil }
            guard
                let chosen = await interaction?.askWritableFolder(
                    message: String(localized: "Choose where to extract \(archiveURL.lastPathComponent)."),
                    suggesting: archiveURL.deletingLastPathComponent())
            else { throw CancellationError() }
            return chosen
        }

        if await FolderAccess.shared.prepare(suggestion) { return suggestion }

        // Under App Sandbox a dropped file grants access to the file, not to
        // the folder holding it. One panel per folder, then never again.
        job.note = String(localized: "Waiting for a destination")
        defer { job.note = nil }
        let hint = String(
            localized:
                "Or allow your home folder once in Settings › Permissions and 7zzUI will not ask again for anything inside it."
        )
        guard
            let chosen = await interaction?.askWritableFolder(
                message: String(
                    localized:
                        "7zzUI needs permission to write into “\(suggestion.lastPathComponent)”. Choose it, or pick somewhere else."
                ) + " " + hint,
                suggesting: suggestion)
        else { throw CancellationError() }
        return chosen
    }

    /// A password the Keychain handed us that the archive then refused is
    /// stale. Dropping it now keeps it from failing again on every open when
    /// the person does not tick "Remember" for the replacement.
    func discardStale(_ loaded: String?, ifStill password: String?, for archive: URL) async {
        guard let loaded, loaded == password else { return }
        await PasswordStore.discard(for: archive)
    }

    func askPassword(
        for archive: URL, job: Job, incorrect: Bool,
        offersKeychain: Bool = true
    ) async -> PasswordAnswer? {
        guard let interaction else { return nil }
        job.note =
            incorrect ? String(localized: "That password did not work") : String(localized: "Waiting for a password")
        defer { job.note = nil }
        return await interaction.askPassword(
            for: archive, incorrect: incorrect,
            offersKeychain: offersKeychain)
    }
}
