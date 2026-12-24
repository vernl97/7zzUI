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

    /// Brings the Keychain in line once `password` has worked: saved when the
    /// person asked for that, and a saved one it proved wrong dropped, so that
    /// does not fail again on every open.
    ///
    /// Never sooner. A refused password is not proof on its own: a damaged
    /// archive, or a file of the same name put in its place, refuses the right
    /// one just the same, and the saved copy may be the only one there is.
    func settleKeychain(
        worked password: String?, remember: Bool, loaded: String?, for archive: URL
    ) async {
        guard let password else { return }
        if remember {
            await PasswordStore.store(password, for: archive)
        } else if let loaded, loaded != password {
            await PasswordStore.discard(for: archive)
        }
    }

    func askPassword(
        for archive: URL, job: Job, incorrect: Bool,
        offersKeychain: Bool = true
    ) async -> PasswordAnswer? {
        guard let interaction else { return nil }
        job.note =
            incorrect ? String(localized: "That password did not work") : String(localized: "Waiting for a password")
        // Others may work while this one waits for a person.
        job.isWaitingForAnswer = true
        job.onStateChange?()
        let answer = await interaction.askPassword(
            for: archive, incorrect: incorrect,
            offersKeychain: offersKeychain)
        job.note = answer == nil ? nil : String(localized: "Waiting")
        await reclaimSlot(for: job)
        job.note = nil
        return answer
    }
}
