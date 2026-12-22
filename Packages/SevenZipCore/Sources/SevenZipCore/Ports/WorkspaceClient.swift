import Foundation

/// Minimal workspace seam so reveal/open actions can be recorded in tests without `NSWorkspace.shared`.
public protocol WorkspaceClient: Sendable {
    // periphery:ignore - public SevenZipCore port consumed by SevenZipCoreTests
    @MainActor func activateFileViewerSelecting(_ fileURLs: [URL])
    // periphery:ignore - public SevenZipCore port consumed by SevenZipCoreTests
    @MainActor @discardableResult func open(_ url: URL) -> Bool
}
