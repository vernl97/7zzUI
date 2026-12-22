//
//  PreviewProvider.swift
//  7zzUIPreview
//
//  Space bar on an archive in the Finder: what is inside it, without
//  opening anything.
//
//  This is the extension the roadmap called possible only because of the
//  framework: an app extension cannot sensibly launch a command line tool,
//  but it can link SevenZipKit and read the entry list in-process.
//

import Foundation
import QuickLookUI
import SevenZipCore
import SevenZipKit
import os

final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let url = request.fileURL
        let html = try await ArchiveListing(url: url).html()
        return QLPreviewReply(dataOfContentType: .html, contentSize: CGSize(width: 720, height: 520)) {
            reply in
            reply.stringEncoding = .utf8
            reply.title = url.lastPathComponent
            return Data(html.utf8)
        }
    }
}

/// An archive's contents as a page: a summary line and the folder tree.
struct ArchiveListing {
    let url: URL

    static let maximumRows = ArchivePreview.maximumRows
    static let maximumSorted = ArchivePreview.maximumSorted

    /// A preview that has not finished reading by now is not worth waiting
    /// for; Quick Look would rather show a reason than spin forever.
    static let timeout: TimeInterval = 15

    /// Builds the page, doing the archive read before any reply exists.
    /// Throws `CancellationError` when the task is cancelled; archive errors
    /// and the timeout become an error page.
    func html() async throws -> String {
        let title = ArchiveListingFormat.escape(url.lastPathComponent)
        let byteFormatter = ByteCountFormatter()
        byteFormatter.countStyle = .file
        do {
            let listing = try await Self.loadListing(for: url)
            let entries = ArchivePreview.visibleEntries(
                listing.entries, totalCount: listing.entryCount)
            let page = ArchiveListingHTML(
                title: title,
                summary: Self.summary(for: listing, byteFormatter: byteFormatter),
                entries: entries,
                totalCount: listing.entryCount,
                byteFormatter: byteFormatter
            ).page()
            try Task.checkCancellation()
            return page
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let reason: String
            if let urlError = error as? URLError, urlError.code == .timedOut {
                reason = URLError(.timedOut).localizedDescription
            } else if let error = error as NSError?,
                error.domain == SZKErrorDomain,
                error.code == SZKError.Code.passwordRequired.rawValue
            {
                reason = String(
                    localized:
                        "The list of files is encrypted. Open the archive in 7zzUI to enter the password."
                )
            } else {
                reason = error.localizedDescription
            }
            return ArchiveListingHTML(
                title: title,
                summary: ArchiveListingFormat.escape(reason),
                entries: [],
                totalCount: 0,
                byteFormatter: byteFormatter
            ).page()
        }
    }

    private static func summary(
        for listing: PreviewListingData, byteFormatter: ByteCountFormatter
    ) -> String {
        let count =
            listing.fileCount == 1
            ? String(localized: "1 file")
            : String(localized: "\(listing.fileCount) files")
        var summary =
            "\(ArchiveListingFormat.escape(listing.formatName)) · \(count) · \(ArchiveListingFormat.bytes(listing.totalBytes, using: byteFormatter))"
        if let packed = listing.physicalSize, listing.totalBytes > 0 {
            summary +=
                " · "
                + String(localized: "\(ArchiveListingFormat.bytes(packed, using: byteFormatter)) on disk")
        }
        if listing.hasEncrypted {
            summary += " · " + String(localized: "encrypted")
        }
        return summary
    }

    /// Reads the bounded listing off the main actor, cancelling the engine's
    /// cooperative checks on both task cancellation and the wall-clock deadline.
    private static func loadListing(for url: URL) async throws -> PreviewListingData {
        let flag = PreviewCancellationFlag()
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeout * 1_000_000_000)
        return try await withTaskCancellationHandler {
            let data: PreviewListingData = try await withCheckedThrowingContinuation {
                continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let listing = try SZKArchive.previewListing(
                            at: url,
                            maximumSorted: UInt(maximumSorted),
                            maximumRows: UInt(maximumRows),
                            passwordProvider: nil,
                            isCancelled: {
                                flag.isCancelled
                                    || DispatchTime.now().uptimeNanoseconds >= deadline
                            })
                        let boxed = listing.entries
                        var entries: [ArchivePreviewEntry] = []
                        entries.reserveCapacity(boxed.count)
                        for entry in boxed {
                            entries.append(
                                ArchivePreviewEntry(
                                    index: Int(entry.index),
                                    path: entry.path,
                                    isDirectory: entry.isDirectory,
                                    isEncrypted: entry.isEncrypted,
                                    size: entry.uncompressedSize?.uint64Value,
                                    modificationDate: entry.modificationDate))
                        }
                        continuation.resume(
                            returning: PreviewListingData(
                                formatName: listing.formatName,
                                physicalSize: listing.physicalSize?.uint64Value,
                                entryCount: Int(listing.entryCount),
                                fileCount: Int(listing.fileCount),
                                totalBytes: listing.totalBytes,
                                hasEncrypted: listing.hasEncrypted,
                                entries: entries))
                    } catch {
                        let nsError = error as NSError
                        if flag.isCancelled {
                            continuation.resume(throwing: CancellationError())
                        } else if DispatchTime.now().uptimeNanoseconds >= deadline,
                            nsError.domain == SZKErrorDomain,
                            nsError.code == SZKError.Code.cancelled.rawValue
                        {
                            continuation.resume(throwing: URLError(.timedOut))
                        } else {
                            continuation.resume(throwing: error)
                        }
                    }
                }
            }
            try Task.checkCancellation()
            return data
        } onCancel: {
            flag.cancel()
        }
    }
}

/// The Sendable values the preview page needs from one archive listing.
nonisolated struct PreviewListingData: Sendable {
    let formatName: String
    let physicalSize: UInt64?
    let entryCount: Int
    let fileCount: Int
    let totalBytes: UInt64
    let hasEncrypted: Bool
    let entries: [ArchivePreviewEntry]
}

/// A flag the engine's cancellation check can read from its background thread.
nonisolated final class PreviewCancellationFlag: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(uncheckedState: false)

    var isCancelled: Bool {
        state.withLock { $0 }
    }

    func cancel() {
        state.withLock { $0 = true }
    }
}

/// Text shared by the summary line and the page's rows. Kept together so
/// PreviewProvider.swift owns what is shown, and ArchiveListingHTML.swift
/// owns how it is laid out.
enum ArchiveListingFormat {
    static func bytes(_ count: UInt64, using formatter: ByteCountFormatter) -> String {
        // Clamping because the saturated total may exceed Int64.max and
        // ByteCountFormatter takes an Int64; saturate rather than trap.
        formatter.string(fromByteCount: Int64(clamping: count))
    }

    static func escape(_ text: String) -> String {
        // Most names and every formatted date need no escaping; return
        // those unchanged instead of running four allocating passes over
        // them. The scalar values are `&`, `<`, `>` and `"`.
        let needsEscaping = text.unicodeScalars.contains {
            $0.value == 38 || $0.value == 60 || $0.value == 62 || $0.value == 34
        }
        guard needsEscaping else { return text }
        return text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// One formatter for every row, matching the old per-row abbreviated
    /// date / shortened time FormatStyle: the template expands to the
    /// locale's abbreviated-month date and shortened time in every locale,
    /// where the `.medium`/`.short` styles fall back to numeric months in
    /// many of them. It zero-pads 24-hour hours (`01:00`); `HH` to `H`
    /// un-pads them (`1:00`), as FormatStyle does.
    static func rowDateFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale.autoupdatingCurrent
        if let format = DateFormatter.dateFormat(
            fromTemplate: "yMMMdjmm", options: 0, locale: Locale.autoupdatingCurrent)
        {
            formatter.dateFormat = format.replacingOccurrences(of: "HH", with: "H")
        } else {
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
        }
        return formatter
    }
}
