import AppKit
import Foundation
import SevenZipCore

/// Production `WorkspaceClient` backed by `NSWorkspace.shared`.
@MainActor
final class SystemWorkspaceClient: WorkspaceClient, @unchecked Sendable {
    static let shared = SystemWorkspaceClient()

    private init() {}

    func activateFileViewerSelecting(_ fileURLs: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(fileURLs)
    }

    @discardableResult
    func open(_ url: URL) -> Bool {
        NSWorkspace.shared.open(url)
    }
}
