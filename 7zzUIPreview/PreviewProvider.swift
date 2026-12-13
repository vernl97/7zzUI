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
import SevenZipKit
import UniformTypeIdentifiers

final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let html = ArchiveListing(url: request.fileURL).html()
        return QLPreviewReply(dataOfContentType: .html, contentSize: CGSize(width: 720, height: 520)) { reply in
            reply.stringEncoding = .utf8
            reply.title = request.fileURL.lastPathComponent
            return Data(html.utf8)
        }
    }
}

/// An archive's contents as a page: a summary line and the folder tree.
struct ArchiveListing {
    let url: URL

    /// Enough to see what an archive is; a forty-thousand-row page helps
    /// nobody and costs the Finder a noticeable pause.
    static let maximumRows = 500

    /// How many entries are ever sorted. Sorting every entry is the costly
    /// step, and a tar with millions of members would otherwise have the
    /// Quick Look process killed for time or memory before it showed a
    /// single row. Past this, rows come in archive order; below it, only
    /// the first `maximumRows` of the sorted order are ever selected
    /// (see `visibleEntries`).
    static let maximumSorted = 20_000

    func html() -> String {
        let title = ArchiveListingFormat.escape(url.lastPathComponent)
        let byteFormatter = ByteCountFormatter()
        byteFormatter.countStyle = .file
        let archive: SZKArchive
        do {
            archive = try SZKArchive(at: url, passwordProvider: nil, isCancelled: nil)
        } catch let error as NSError {
            let reason =
                error.domain == SZKErrorDomain && error.code == SZKError.Code.passwordRequired.rawValue
                ? String(localized: "The list of files is encrypted. Open the archive in 7zzUI to enter the password.")
                : error.localizedDescription
            return ArchiveListingHTML(
                title: title,
                summary: ArchiveListingFormat.escape(reason),
                entries: [],
                totalCount: 0,
                byteFormatter: byteFormatter
            ).page()
        }

        // `entries` is a copy property, so take it once and derive the
        // file count, the saturated total and the encrypted flag in a
        // single pass, instead of materialising a filtered copy of up
        // to `maximumSorted` entries and scanning the list again.
        let entries = archive.entries
        var fileCount = 0
        var total: UInt64 = 0
        var hasEncrypted = false
        for entry in entries {
            if entry.isEncrypted {
                hasEncrypted = true
            }
            guard !entry.isDirectory else { continue }
            fileCount += 1
            // Wrapping `+` would trap on a malformed archive that claims
            // sizes summing past UInt64; saturate instead.
            let (sum, overflow) =
                total.addingReportingOverflow(entry.uncompressedSize?.uint64Value ?? 0)
            total = overflow ? UInt64.max : sum
        }
        let count =
            fileCount == 1
            ? String(localized: "1 file")
            : String(localized: "\(fileCount) files")
        var summary =
            "\(ArchiveListingFormat.escape(archive.formatName)) · \(count) · \(ArchiveListingFormat.bytes(total, using: byteFormatter))"
        if let packed = archive.physicalSize?.uint64Value, total > 0 {
            summary += " · " + String(localized: "\(ArchiveListingFormat.bytes(packed, using: byteFormatter)) on disk")
        }
        if hasEncrypted {
            summary += " · " + String(localized: "encrypted")
        }

        return ArchiveListingHTML(
            title: title,
            summary: summary,
            entries: Self.visibleEntries(entries),
            totalCount: entries.count,
            byteFormatter: byteFormatter
        ).page()
    }

    /// The entries to show, in path order.
    ///
    /// Only the first `maximumRows` of the sorted order are ever rendered,
    /// so sorting every candidate is wasted work: a bounded max-heap keeps
    /// the smallest paths seen so far, comparing each new entry once
    /// against the current worst at the heap root and only re-heaping when
    /// it displaces it. That is roughly one comparison per entry plus
    /// sorting `maximumRows` paths, instead of a full sort of up to
    /// `maximumSorted` paths. Comparison is numeric and case-insensitive
    /// (so `file2` precedes `file10`), done on NSStrings, whose compare
    /// reuses a cached collator where String's builds one per call; the
    /// archive index breaks ties so equal paths keep archive order, as a
    /// stable sort would.
    private static func visibleEntries(_ entries: [SZKArchiveEntry]) -> [SZKArchiveEntry] {
        guard entries.count <= maximumSorted else {
            return Array(entries.prefix(maximumRows))
        }
        let paths = entries.map(\.path)
        func isBefore(_ lhs: Int, _ rhs: Int) -> Bool {
            let comparison = (paths[lhs] as NSString).compare(paths[rhs], options: [.numeric, .caseInsensitive])
            return comparison == .orderedAscending || (comparison == .orderedSame && lhs < rhs)
        }
        let limit = min(entries.count, maximumRows)
        if entries.count <= limit {
            return entries.indices.sorted(by: isBefore).map { entries[$0] }
        }
        var heap: [Int] = []
        heap.reserveCapacity(limit)
        func siftUp(from index: Int) {
            var child = index
            while child > 0 {
                let parent = (child - 1) / 2
                guard isBefore(heap[parent], heap[child]) else { return }
                heap.swapAt(parent, child)
                child = parent
            }
        }
        func siftDown(from index: Int) {
            var parent = index
            while true {
                var largest = parent
                let left = parent * 2 + 1
                let right = left + 1
                if left < heap.count && isBefore(heap[largest], heap[left]) {
                    largest = left
                }
                if right < heap.count && isBefore(heap[largest], heap[right]) {
                    largest = right
                }
                guard largest != parent else { return }
                heap.swapAt(parent, largest)
                parent = largest
            }
        }
        for index in entries.indices {
            if heap.count < limit {
                heap.append(index)
                siftUp(from: heap.count - 1)
            } else if isBefore(index, heap[0]) {
                heap[0] = index
                siftDown(from: 0)
            }
        }
        return heap.sorted(by: isBefore).map { entries[$0] }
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
