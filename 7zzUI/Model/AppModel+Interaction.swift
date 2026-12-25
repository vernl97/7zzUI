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
            isProgressWindowOpen || queue.runningJobs.contains { progressJobIDSet.contains($0.id) }
        if useProgressWindow {
            if !isProgressWindowOpen { show(.progress) }
        } else if !isMainWindowOpen {
            show(.main)
        }
        if let app = NSApp { app.activate() }
        // Cancelling the job must close the sheet: a prompt nobody dismisses
        // would otherwise hold its job open. `cancel()` is idempotent, which
        // keeps the continuation to a single resume however the sheet and the
        // cancellation race.
        let holder = PromptHolder()
        let promptID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let prompt = PasswordPrompt(
                    id: promptID,
                    archiveName: archive.lastPathComponent,
                    incorrect: incorrect,
                    offersKeychain: offersKeychain && preferences.offersKeychain
                ) { [weak self] answer in
                    self?.finishPasswordPrompt(id: promptID, useProgressWindow: useProgressWindow)
                    continuation.resume(returning: answer)
                }
                holder.prompt = prompt
                presentPasswordPrompt(prompt, useProgressWindow: useProgressWindow)
                // Cancelled before the sheet existed: the handler found no
                // prompt to close, so close it here.
                if Task.isCancelled { prompt.cancel() }
            }
        } onCancel: {
            Task { @MainActor in holder.prompt?.cancel() }
        }
    }

    /// Shows a prompt if its window's slot is free, otherwise queues it so
    /// concurrent jobs never overwrite a continuation that is still waiting.
    func presentPasswordPrompt(_ prompt: PasswordPrompt, useProgressWindow: Bool) {
        if useProgressWindow {
            if progressPasswordPrompt == nil {
                progressPasswordPrompt = prompt
            } else {
                queuedProgressPasswordPrompts.append(prompt)
            }
        } else {
            if mainPasswordPrompt == nil {
                mainPasswordPrompt = prompt
            } else {
                queuedMainPasswordPrompts.append(prompt)
            }
        }
    }

    /// Removes a finished or cancelled prompt and brings forward the next
    /// waiting one for the same window.
    func finishPasswordPrompt(id: UUID, useProgressWindow: Bool) {
        if useProgressWindow {
            if progressPasswordPrompt?.id == id {
                progressPasswordPrompt =
                    queuedProgressPasswordPrompts.isEmpty
                    ? nil : queuedProgressPasswordPrompts.removeFirst()
            } else {
                queuedProgressPasswordPrompts.removeAll { $0.id == id }
            }
        } else {
            if mainPasswordPrompt?.id == id {
                mainPasswordPrompt =
                    queuedMainPasswordPrompts.isEmpty
                    ? nil : queuedMainPasswordPrompts.removeFirst()
            } else {
                queuedMainPasswordPrompts.removeAll { $0.id == id }
            }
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
        guard await FolderAccess.shared.grant(chosen) else {
            let alert = NSAlert()
            alert.messageText = String(localized: "“\(chosen.lastPathComponent)” cannot be written to.")
            alert.informativeText =
                String(localized: "Choose a folder inside your home folder or on a writable drive.")
            alert.runModal()
            return nil
        }
        return chosen
    }

    func offerToKeep(_ files: [URL], archiveName: String) async {
        while true {
            let alert = NSAlert()
            alert.messageText =
                files.count == 1
                ? String(localized: "“\(files[0].lastPathComponent)” was changed in another app.")
                : String(localized: "\(files.count) files were changed in another app.")
            alert.informativeText = String(
                localized: "The changes are not in “\(archiveName)” and will be lost unless you save a copy.")
            alert.addButton(withTitle: String(localized: "Save a Copy…"))
            alert.addButton(withTitle: String(localized: "Discard Changes")).hasDestructiveAction = true
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            // Backing out of the panel is not an answer to the question.
            guard
                let folder = await askWritableFolder(
                    message: String(localized: "Choose where to save the changed files."), suggesting: nil)
            else { continue }
            do {
                let saved = try await ArchiveBrowser.save(files, into: folder)
                NSWorkspace.shared.activateFileViewerSelecting(saved)
                return
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }
}

/// Hands the prompt to a cancellation handler, which cannot see inside the
/// continuation that creates it. Only touched on the main actor.
nonisolated final class PromptHolder: @unchecked Sendable {
    var prompt: PasswordPrompt?
}
