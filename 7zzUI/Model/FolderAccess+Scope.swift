//
//  FolderAccess+Scope.swift
//  7zzUI
//
//  Security-scoped access and the slow sandbox operations behind
//  FolderAccess, injectable so tests can count starts/stops and hold resolves.
//

import Foundation

/// Injectable security-scoped access calls so tests can count starts and stops.
nonisolated struct SecurityScope: Sendable {
    var start: @Sendable (URL) -> Bool
    var stop: @Sendable (URL) -> Void

    static let live = SecurityScope(
        start: { $0.startAccessingSecurityScopedResource() },
        stop: { $0.stopAccessingSecurityScopedResource() })
}

/// Holds security-scoped access to `urls` for the duration of `body`.
///
/// The sandbox XPC calls run off the main actor. Cancellation while access is
/// being started still stops whatever was started before throwing, so starts
/// and stops stay balanced.
@MainActor
func withSecurityScopedAccess<T>(
    to urls: [URL], scope: SecurityScope = .live,
    _ body: () async throws -> T
) async throws -> T {
    let starts = scope.start
    let startTask = Task.detached(priority: .userInitiated) {
        var started: [URL] = []
        for url in urls {
            if Task.isCancelled { break }
            if starts(url) { started.append(url) }
        }
        return started
    }
    let started = await withTaskCancellationHandler {
        await startTask.value
    } onCancel: {
        startTask.cancel()
    }
    let stops = scope.stop
    func stop() async {
        guard !started.isEmpty else { return }
        await Task.detached(priority: .userInitiated) {
            started.forEach { stops($0) }
        }.value
    }
    if Task.isCancelled {
        await stop()
        throw CancellationError()
    }
    do {
        let result = try await body()
        await stop()
        return result
    } catch {
        await stop()
        throw error
    }
}

/// The slow sandbox operations of `FolderAccess`, injectable for tests.
nonisolated struct FolderAccessOperations: Sendable {
    var probe: @Sendable (String) -> Bool
    var resolve: @Sendable (Data) -> (url: URL, stale: Bool)?
    var makeBookmark: @Sendable (URL) -> Data?
    var start: @Sendable (URL) -> Bool
    var stop: @Sendable (URL) -> Void

    static let live = FolderAccessOperations(
        probe: { FolderAccess.probeWritable($0) },
        resolve: { bookmark in
            var stale = false
            guard
                let url = try? URL(
                    resolvingBookmarkData: bookmark,
                    options: .withSecurityScope,
                    relativeTo: nil,
                    bookmarkDataIsStale: &stale)
            else { return nil }
            return (url, stale)
        },
        makeBookmark: { url in
            try? url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil)
        },
        start: { $0.startAccessingSecurityScopedResource() },
        stop: { $0.stopAccessingSecurityScopedResource() })
}
