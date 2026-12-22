//
//  ArchivePromiseDelegate.swift
//  7zzUI
//
//  The file promises a drag out and a ⌘C hand to the Finder: the entry is
//  unpacked only once the Finder says where it should land. Both routes
//  write the exact same promise, so the delegate lives here, apart from
//  either of them.
//

import AppKit
import SevenZipCore
import UniformTypeIdentifiers

/// What one promise stands for: the entry, and the level it came from.
struct DragPayload {
    let node: ArchiveNode
    let level: ArchiveBrowser.Level.ID
}

/// Fulfils `NSFilePromiseProvider`s for `DragOut.swift` and
/// `BrowserPasteboard.swift`. A provider holds its delegate weakly, so both
/// keep one alive for as long as their promises can be asked for.
final class ArchivePromiseDelegate: NSObject, NSFilePromiseProviderDelegate {
    weak var browser: ArchiveBrowser?

    /// Where promises are kept: off the main thread, which the unpacking
    /// they wait for needs.
    private nonisolated let promiseQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()

    /// A provider for `node` as it stood in `level`.
    static func provider(
        for node: ArchiveNode, from level: ArchiveBrowser.Level.ID,
        delegate: any NSFilePromiseProviderDelegate
    ) -> NSFilePromiseProvider {
        let provider = NSFilePromiseProvider(fileType: fileType(of: node), delegate: delegate)
        provider.userInfo = DragPayload(node: node, level: level)
        return provider
    }

    static func fileType(of node: ArchiveNode) -> String {
        if node.isDirectory { return UTType.folder.identifier }
        let ext = (node.name as NSString).pathExtension
        return (UTType(filenameExtension: ext) ?? .data).identifier
    }

    // MARK: NSFilePromiseProviderDelegate

    nonisolated func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        fileNameForType fileType: String
    ) -> String {
        (filePromiseProvider.userInfo as? DragPayload)?.node.name ?? "Untitled"
    }

    nonisolated func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        writePromiseTo url: URL,
        completionHandler: @escaping @Sendable ((any Error)?) -> Void
    ) {
        guard let payload = filePromiseProvider.userInfo as? DragPayload else {
            completionHandler(CocoaError(.fileWriteUnknown))
            return
        }
        let node = payload.node
        let level = payload.level
        Task { @MainActor [weak self] in
            // A window closed before the drop, or an unpacking that did not
            // happen: the browser has already said why, if there was a why.
            guard let browser = self?.browser, browser.beginReading() else {
                completionHandler(CocoaError(.userCancelled))
                return
            }
            // Held until the copy is made: closing the window meanwhile
            // would delete the file from under it.
            guard let source = await browser.fileForDrag(node, from: level) else {
                browser.endReading()
                completionHandler(CocoaError(.userCancelled))
                return
            }
            let quarantine =
                browser.preferences.inheritsQuarantineFromDownloads ? browser.archiveQuarantine : nil
            let error = await Task.detached(priority: .userInitiated) { () -> (any Error)? in
                do {
                    try ArchivePromiseDelegate.deliver(source, to: url, quarantine: quarantine)
                    return nil
                } catch {
                    return error
                }
            }.value
            browser.endReading()
            completionHandler(error)
        }
    }

    nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        promiseQueue
    }

    /// Copies what was unpacked to where the Finder asked for it. A clone on
    /// APFS when the two share a volume, so a large entry costs no space
    /// twice. The unpacked copy stays: a second drag or copy reuses it.
    nonisolated static func deliver(
        _ source: URL, to destination: URL, quarantine: Quarantine.Properties? = nil
    ) throws {
        try FileManager.default.copyItem(at: source, to: destination)
        if let quarantine { Quarantine.apply(quarantine, to: destination) }
    }
}
