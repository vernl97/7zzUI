//
//  AppModel+Interaction.swift
//  7zzUI
//
//  The two questions a running job can ask a person: a password, and
//  a folder it may write to.
//

import AppKit
import Foundation

extension AppModel {
    func askPassword(for archive: URL, incorrect: Bool, offersKeychain: Bool) async -> PasswordAnswer? {
        let useProgressWindow =
            isProgressWindowOpen || (queue.runningJob.map { progressJobIDs.contains($0.id) } ?? false)
        if useProgressWindow {
            if !isProgressWindowOpen { show(.progress) }
        } else if !isMainWindowOpen {
            show(.main)
        }
        if let app = NSApp { app.activate() }
        // Cancelling the job must close the sheet: jobs run one at a time, so
        // a sheet nobody dismisses would hold the whole queue. `cancel()` is
        // idempotent, which keeps the continuation to a single resume however
        // the sheet and the cancellation race.
        let holder = PromptHolder()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let prompt = PasswordPrompt(
                    archiveName: archive.lastPathComponent,
                    incorrect: incorrect,
                    offersKeychain: offersKeychain && preferences.offersKeychain
                ) { [weak self] answer in
                    if useProgressWindow {
                        self?.progressPasswordPrompt = nil
                    } else {
                        self?.mainPasswordPrompt = nil
                    }
                    continuation.resume(returning: answer)
                }
                holder.prompt = prompt
                if useProgressWindow {
                    progressPasswordPrompt = prompt
                } else {
                    mainPasswordPrompt = prompt
                }
                // Cancelled before the sheet existed: the handler found no
                // prompt to close, so close it here.
                if Task.isCancelled { prompt.cancel() }
            }
        } onCancel: {
            Task { @MainActor in holder.prompt?.cancel() }
        }
    }

    func askWritableFolder(message: String, suggesting: URL?) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = message
        panel.prompt = String(localized: "Use This Folder")
        if let suggesting { panel.directoryURL = suggesting }

        guard panel.runModal() == .OK, let chosen = panel.url else { return nil }
        guard FolderAccess.shared.grant(chosen) else {
            let alert = NSAlert()
            alert.messageText = String(localized: "“\(chosen.lastPathComponent)” cannot be written to.")
            alert.informativeText =
                String(localized: "Choose a folder inside your home folder or on a writable drive.")
            alert.runModal()
            return nil
        }
        return chosen
    }
}

/// Hands the prompt to a cancellation handler, which cannot see inside the
/// continuation that creates it. Only touched on the main actor.
nonisolated final class PromptHolder: @unchecked Sendable {
    var prompt: PasswordPrompt?
}
