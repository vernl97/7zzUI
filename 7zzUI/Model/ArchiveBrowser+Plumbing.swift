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
        ensureCurrentLevelSorted()
        refreshMatches()
    }

    /// Sorts the visible level off the main actor unless it already carries
    /// the current order. Hidden parents are left stale until they are popped
    /// back to, so changing the column sort only pays for what is on screen.
    func ensureCurrentLevelSorted() {
        guard let position = levels.indices.last else { return }
        let comparators = sortOrder
        guard !levels[position].tree.isSorted(by: comparators) else {
            // Returning to the order this level already has must also discard
            // any slower sort for the order in between.
            if resortTask != nil {
                resortTask?.cancel()
                resortTask = nil
                resortGeneration += 1
            }
            return
        }
        let levelID = levels[position].id
        let snapshot = levels[position].tree.sortSnapshot()
        resortTask?.cancel()
        resortGeneration += 1
        let generation = resortGeneration
        resortTask = Task.detached(priority: .userInitiated) { [weak self] in
            if Task.isCancelled {
                await self?.applyResort(nil, levelID: levelID, generation: generation)
                return
            }
            let plan = snapshot.sorted(using: comparators)
            guard !Task.isCancelled else {
                await self?.applyResort(nil, levelID: levelID, generation: generation)
                return
            }
            await self?.applyResort(
                plan, levelID: levelID, generation: generation)
        }
    }

    private func applyResort(
        _ plan: ArchiveTreeSortPlan?, levelID: Level.ID, generation: Int
    ) {
        guard generation == resortGeneration else { return }
        resortTask = nil
        guard let plan, let position = levels.firstIndex(where: { $0.id == levelID }) else { return }
        levels[position].tree.apply(plan)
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
        matchesTask?.cancel()
        matchesTask = nil
        matchesGeneration += 1
        // Empty query with the everything filter clears synchronously:
        // there is no work to defer, and an empty result is always current.
        guard isShowingMatches, let tree = current?.tree else {
            if !matches.isEmpty { matches = [] }
            matchesTree = nil
            if isSearching { isSearching = false }
            return
        }
        // Rows of a replaced tree must go at once: their ids now name other
        // entries, and a delete or an extract would act on the wrong file.
        let isNewTree = matchesTree !== tree.childOrder
        if isNewTree {
            if !matches.isEmpty { matches = [] }
            matchesTree = tree.childOrder
        }
        if !isSearching { isSearching = true }
        let generation = matchesGeneration
        let query = searchText
        let filter = self.filter
        let comparators = sortOrder
        matchesTask = Task.detached(priority: .userInitiated) { [weak self] in
            // Typing coalesces: only the query that rests for a moment is
            // scanned, and each newer keystroke cancels the wait before it.
            do {
                if !isNewTree { try await Task.sleep(for: .milliseconds(120)) }
            } catch {
                await self?.applyMatches(nil, generation: generation)
                return
            }
            guard !Task.isCancelled else {
                await self?.applyMatches(nil, generation: generation)
                return
            }
            let found = tree.matches(query, filter: filter, comparators: comparators)
            guard !Task.isCancelled else {
                await self?.applyMatches(nil, generation: generation)
                return
            }
            await self?.applyMatches(found, generation: generation)
        }
    }

    private func applyMatches(_ found: [ArchiveNode]?, generation: Int) {
        guard generation == matchesGeneration else { return }
        matchesTask = nil
        if let found { matches = found }
        isSearching = false
    }

    /// Waits until queued sorting and searching have settled. Tests only.
    func waitForPendingWork() async {
        while resortTask != nil || matchesTask != nil {
            let resort = resortTask
            let matches = matchesTask
            await resort?.value
            await matches?.value
        }
    }

    func cancelPendingWork() {
        resortTask?.cancel()
        matchesTask?.cancel()
        resortTask = nil
        matchesTask = nil
        isSearching = false
        resortGeneration += 1
        matchesGeneration += 1
    }

    /// Keeps a password that has just worked for the rest of the window.
    func remember(_ password: String?, for level: Level) async {
        guard let password, let position = levels.firstIndex(where: { $0.id == level.id }) else { return }
        levels[position].password = password
        if position == 0 { await dropSavedPassword(disprovedBy: password) }
    }

    /// The saved password is dropped only once another one has worked: being
    /// refused may as well mean a damaged archive.
    func dropSavedPassword(disprovedBy password: String?) async {
        guard let password, let loaded = loadedKeychainPassword, loaded != password else { return }
        loadedKeychainPassword = nil
        await PasswordStore.discard(for: url)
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
        let coalescer = ProgressCoalescer { progress in
            guard let activity else { return }
            if activity.totalBytes != progress.totalBytes { activity.totalBytes = progress.totalBytes }
            if activity.completedBytes != progress.completedBytes {
                activity.completedBytes = progress.completedBytes
            }
        }
        return { progress in
            coalescer.offer(progress)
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
