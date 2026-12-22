//
//  ArchiveBrowser+History.swift
//  7zzUI
//
//  Back and Forward through whole stacks, the way Finder keeps
//  whole windows.
//

import AppKit
import Foundation
import Observation
import SevenZipKit

extension ArchiveBrowser {
    // MARK: - History

    /// How many places Back remembers. Older ones fall off the front.
    nonisolated static let historyLimit = 50
    /// How many distinct nested archives history snapshots may keep alive.
    nonisolated static let nestedArchiveHistoryLimit = 16

    var canGoBackInHistory: Bool { !backHistory.isEmpty }
    var canGoForwardInHistory: Bool { !forwardHistory.isEmpty }

    /// The place before the last one, the way Finder's Back does.
    func goBackInHistory() {
        guard let previous = backHistory.popLast() else { return }
        forwardHistory.append(levels)
        trimHistory()
        restore(previous)
    }

    func goForwardInHistory() {
        guard let next = forwardHistory.popLast() else { return }
        backHistory.append(levels)
        trimHistory()
        restore(next)
    }

    private func restore(_ stack: [Level]) {
        // A password found since the snapshot was taken still holds.
        let known = Dictionary(levels.map { ($0.id, $0.password) }, uniquingKeysWith: { a, _ in a })
        var stack = stack
        for position in stack.indices where stack[position].password == nil {
            stack[position].password = known[stack[position].id] ?? nil
        }
        withoutHistory { levels = stack }
        selection = []
        // Only the visible level is checked; its hidden parents re-sort when
        // they are popped back to if their stored order is stale.
        ensureCurrentLevelSorted()
        refreshMatches()
    }

    func recordVisit(leaving old: [Level]) {
        guard !isRewritingHistory, !old.isEmpty else { return }
        let moved =
            old.map(\.id) != levels.map(\.id)
            || old.map(\.folderPath) != levels.map(\.folderPath)
        guard moved else { return }
        backHistory.append(old)
        forwardHistory = []
        trimHistory()
    }

    /// Drops the oldest history snapshots until both the depth and the number
    /// of distinct nested archives they retain are bounded. Reopening a nested
    /// archive without its handle could need a password or a scratch copy that
    /// is gone, so history keeps recent handles within these caps instead.
    private func trimHistory() {
        while backHistory.count + forwardHistory.count > Self.historyLimit {
            removeOldestHistoryEntry()
        }
        while distinctNestedArchiveCount() > Self.nestedArchiveHistoryLimit {
            guard removeOldestHistoryEntry() else { break }
        }
    }

    @discardableResult
    private func removeOldestHistoryEntry() -> Bool {
        if !backHistory.isEmpty {
            backHistory.removeFirst()
            return true
        }
        if !forwardHistory.isEmpty {
            forwardHistory.removeFirst()
            return true
        }
        return false
    }

    private func distinctNestedArchiveCount() -> Int {
        var archives: Set<ObjectIdentifier> = []
        for stack in backHistory {
            for level in stack.dropFirst() { archives.insert(ObjectIdentifier(level.archive)) }
        }
        for stack in forwardHistory {
            for level in stack.dropFirst() { archives.insert(ObjectIdentifier(level.archive)) }
        }
        return archives.count
    }

    func withoutHistory(_ change: () -> Void) {
        isRewritingHistory = true
        defer { isRewritingHistory = false }
        change()
    }
}
