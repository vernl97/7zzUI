//
//  Archive.swift
//  7zzUI
//
//  Async Swift wrapper around SZKArchive.
//

import Foundation
@preconcurrency import SevenZipKit

/// Asked for a password. Return `nil` to give up, which surfaces as
/// `SZKError.cancelled`.
public typealias PasswordProvider = @Sendable () -> String?

/// Called as work proceeds, off the main actor. Throwing is not how you stop
/// an operation — cancel the enclosing `Task` instead.
public typealias ProgressObserver = @Sendable (ArchiveProgress) -> Void

/// A snapshot of an operation in flight.
nonisolated public struct ArchiveProgress: Sendable {
    public let totalBytes: UInt64
    public let completedBytes: UInt64
    /// How far the engine has read through the archive file, and its size;
    /// `archiveBytesRead` is set only while `totalBytes` is 0: gzip learns
    /// how big it unpacks to only by decoding to the end.
    public let archiveBytesRead: UInt64
    public let archiveSize: UInt64
    public let currentPath: String

    init(_ progress: SZKProgress) {
        totalBytes = progress.totalBytes
        completedBytes = progress.completedBytes
        archiveBytesRead = progress.archiveBytesRead
        archiveSize = progress.archiveSize
        currentPath = progress.currentPath
    }
}

/// What an operation did, reported even when it ended in an error.
nonisolated public struct ArchiveOutcome: Sendable {
    public let files: UInt64
    public let folders: UInt64
    public let bytes: UInt64
    /// Bytes the engine decoded. Larger than `bytes` for a partial extract
    /// from a solid archive, which decodes a whole block to reach one entry.
    public let processedBytes: UInt64
    public let archiveSize: UInt64
    /// Entries that failed while the run carried on.
    public let entryErrors: [NSError]

    init(
        files: UInt64 = 0, folders: UInt64 = 0, bytes: UInt64 = 0, processedBytes: UInt64 = 0,
        archiveSize: UInt64 = 0, entryErrors: [NSError] = []
    ) {
        self.files = files
        self.folders = folders
        self.bytes = bytes
        self.processedBytes = processedBytes
        self.archiveSize = archiveSize
        self.entryErrors = entryErrors
    }

    /// The same outcome with more failures: sources set aside before the
    /// engine ever saw them.
    func adding(entryErrors more: [NSError]) -> ArchiveOutcome {
        ArchiveOutcome(
            files: files, folders: folders, bytes: bytes, processedBytes: processedBytes,
            archiveSize: archiveSize, entryErrors: more + entryErrors)
    }

    init(_ outcome: SZKOutcome) {
        files = outcome.fileCount
        folders = outcome.folderCount
        bytes = outcome.byteCount
        processedBytes = outcome.processedByteCount
        archiveSize = outcome.archiveSize
        entryErrors = outcome.entryErrors as [NSError]
    }
}

/// Checksums of a set of files, or of an archive's entries.
nonisolated public struct HashReport: Sendable {
    public struct Item: Sendable, Identifiable {
        public let id: Int
        public let path: String
        public let isDirectory: Bool
        public let size: UInt64
        /// One per method, in `methods` order; empty for a folder.
        public let digests: [String]
    }

    /// As the engine names them: `CRC32`, `SHA256`…
    public let methods: [String]
    public let items: [Item]
    /// 7-Zip's "sum of data", one per method over every file.
    public let dataSums: [String]
    public let files: UInt64
    public let bytes: UInt64
    public let failures: [NSError]

    init(
        methods: [String], items: [Item], dataSums: [String], files: UInt64, bytes: UInt64,
        failures: [NSError]
    ) {
        self.methods = methods
        self.items = items
        self.dataSums = dataSums
        self.files = files
        self.bytes = bytes
        self.failures = failures
    }

    init(_ report: SZKHashReport) {
        methods = report.methods
        let reportItems = report.items
        var converted: [Item] = []
        converted.reserveCapacity(reportItems.count)
        for (position, item) in reportItems.enumerated() {
            converted.append(
                Item(
                    id: position, path: item.path, isDirectory: item.isDirectory,
                    size: item.size, digests: item.digests))
        }
        items = converted
        dataSums = report.dataSums
        files = report.fileCount
        bytes = report.byteCount
        failures = report.failures as [NSError]
    }
}

/// An open archive.
///
/// Reads and writes run on a private serial queue, so `await`ing them never
/// blocks the caller. 7-Zip handlers keep position state on the underlying
/// stream, which is why the queue is serial: one operation at a time per
/// archive. Open the file twice if you want two running at once.
nonisolated public final class Archive: @unchecked Sendable {
    let queue: DispatchQueue
    let archive: SZKArchive

    public let formatName: String
    public let hasEncryptedHeader: Bool
    public let volumeCount: Int
    public let additionalVolumeURLs: [URL]
    public let entries: [SZKArchiveEntry]
    /// Whether any entry needs a password. Worked out here, off the main
    /// actor: every operation asks before it starts.
    public let hasEncryptedEntries: Bool
    /// For an archive read in place out of another: that archive, which this
    /// one reads through and therefore keeps alive.
    public let parent: Archive?
    /// The entry path this archive has inside `parent`.
    public let pathInParent: String?
    /// Why this archive cannot be edited, or `nil` when it can. Fixed at
    /// open: it depends on the format and how the file was reached.
    public let reasonNotModifiable: String?

    init(_ archive: SZKArchive, parent: Archive? = nil) {
        self.archive = archive
        // A nested archive reads through its parent's stream, so the two
        // must never run at once: they share the parent's queue.
        self.queue =
            parent?.queue
            ?? DispatchQueue(label: "com.lahloh.7zzUI.archive.\(ObjectIdentifier(archive).hashValue)")
        self.parent = parent
        pathInParent = archive.pathInParent
        // Writing a nested archive would produce a new copy of it, not a new
        // copy of the file that holds it.
        reasonNotModifiable =
            parent == nil
            ? archive.reasonNotModifiable
            : "this archive is inside another one"
        formatName = archive.formatName
        hasEncryptedHeader = archive.hasEncryptedHeader
        volumeCount = Int(archive.volumeCount)
        additionalVolumeURLs = archive.additionalVolumeURLs
        entries = archive.entries
        hasEncryptedEntries = entries.contains(where: \.isEncrypted)
    }

    /// Whether any entry at `indexes` needs a password; `nil` is all of them.
    func hasEncryptedEntries(at indexes: IndexSet?) -> Bool {
        guard hasEncryptedEntries, let indexes else { return hasEncryptedEntries }
        return indexes.contains { entries.indices.contains($0) && entries[$0].isEncrypted }
    }
}
