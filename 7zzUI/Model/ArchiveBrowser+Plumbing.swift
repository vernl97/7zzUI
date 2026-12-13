//
//  ArchiveBrowser+Plumbing.swift
//  7zzUI
//
//  The plumbing underneath the window's actions: sorting, matches,
//  activities, and passwords.
//

import AppKit
import Foundation
import Observation
import SevenZipKit

extension ArchiveBrowser {
    // MARK: - Plumbing

    func resort() {
        for position in levels.indices {
            levels[position].tree.sort(using: sortOrder)
        }
        refreshMatches()
    }

    /// Recomputes the stored `isShowingMatches` from the live query and
    /// filter. Called only from their observers, once per change, so rows
    /// never trim the search text while rendering.
    func updateIsShowingMatches() {
        let showing =
            !searchText.trimmingCharacters(in: .whitespaces).isEmpty || filter != .everything
        if showing != isShowingMatches { isShowingMatches = showing }
    }

    /// Rebuilds the cached breadcrumb trail for the current level. Called
    /// from the `levels` observer, which fires for every `folderPath`
    /// change as well as for stack and tree replacements.
    func updateFolderTrailCache() {
        let trail: [ArchiveNode]
        if let level = current {
            let components = ArchiveTree.components(of: level.folderPath)
            trail = components.indices.compactMap {
                level.tree.folder(at: components[...$0].joined(separator: "/"))
            }
        } else {
            trail = []
        }
        let unchanged =
            trail.count == folderTrail.count
            && zip(trail, folderTrail).allSatisfy { $0.0 === $0.1 }
        if !unchanged { folderTrail = trail }
    }

    func refreshMatches() {
        // Empty query with the everything filter clears synchronously:
        // callers (and tests) read `matches` straight after setting
        // `searchText`, so this must never be debounced or deferred.
        guard isShowingMatches, let tree = current?.tree else {
            if !matches.isEmpty { matches = [] }
            return
        }
        matches = tree.matches(searchText, filter: filter, comparators: sortOrder)
    }

    func remember(_ password: String?, for level: Level) {
        guard let password, let position = levels.firstIndex(where: { $0.id == level.id }) else { return }
        levels[position].password = password
    }

    /// Runs `work` as one of the browser's activities, so the window can show
    /// it and the person can stop it. It removes only itself when done.
    func perform<T: Sendable>(
        _ activity: BrowserActivity,
        _ work: @escaping @MainActor () async throws -> T
    )
        async -> Result<T, any Error>
    {
        activities.append(activity)
        defer { activities.removeAll { $0 === activity } }
        let task = Task { @MainActor in
            do { return Result<T, any Error>.success(try await work()) } catch { return .failure(error) }
        }
        activity.onCancel = { task.cancel() }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func progressSink(_ activity: BrowserActivity?) -> ProgressObserver {
        let throttle = ProgressThrottle()
        return { progress in
            guard throttle.allow() else { return }
            Task { @MainActor in
                activity?.totalBytes = progress.totalBytes
                activity?.completedBytes = progress.completedBytes
            }
        }
    }

    /// The keychain is only offered for the archive file itself: a password
    /// keyed to a path inside a scratch folder would be forgotten at once.
    func askPassword(
        for name: String, incorrect: Bool,
        offersKeychain: Bool = false
    ) async -> PasswordAnswer? {
        // A second prompt must not overwrite a pending one: the first
        // continuation would never resume. Cancelling answers it with nil.
        passwordPrompt?.cancel()
        let holder = PromptHolder()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let prompt = PasswordPrompt(
                    archiveName: name, incorrect: incorrect,
                    offersKeychain: offersKeychain
                ) { [weak self, weak holder] answer in
                    // Only clear our own sheet: a cancelled older prompt
                    // finishing late must not close its replacement.
                    if let self, let prompt = holder?.prompt, self.passwordPrompt === prompt {
                        self.passwordPrompt = nil
                    }
                    continuation.resume(returning: answer)
                }
                holder.prompt = prompt
                passwordPrompt = prompt
                // Cancelled before the sheet existed: the handler found no
                // prompt to close, so close it here.
                if Task.isCancelled { prompt.cancel() }
            }
        } onCancel: {
            Task { @MainActor in holder.prompt?.cancel() }
        }
    }

    nonisolated func provider(_ password: String?) -> PasswordProvider? {
        guard let password else { return nil }
        return { password }
    }
}
