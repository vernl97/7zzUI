import Foundation
import SevenZipCore

/// Recording `WorkspaceClient` fake for tests.
@MainActor
public final class RecordingWorkspaceClient: WorkspaceClient, @unchecked Sendable {
    public private(set) var revealedBatches: [[URL]] = []
    public private(set) var openedURLs: [URL] = []
    public var openResult = true

    public init() {}

    public func activateFileViewerSelecting(_ fileURLs: [URL]) {
        revealedBatches.append(fileURLs)
    }

    @discardableResult
    public func open(_ url: URL) -> Bool {
        openedURLs.append(url)
        return openResult
    }
}
