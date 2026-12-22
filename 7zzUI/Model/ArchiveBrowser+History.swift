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

    var canGoBackInHistory: Bool { !backHistory.isEmpty }
    var canGoForwardInHistory: Bool { !forwardHistory.isEmpty }

    /// The place before the last one, the way Finder's Back does.
    func goBackInHistory() {
        guard let previous = backHistory.popLast() else { return }
        forwardHistory.append(levels)
        restore(previous)
    }

    func goForwardInHistory() {
        guard let next = forwardHistory.popLast() else { return }
        backHistory.append(levels)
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
    }

    func withoutHistory(_ change: () -> Void) {
        isRewritingHistory = true
        defer { isRewritingHistory = false }
        change()
    }
}
