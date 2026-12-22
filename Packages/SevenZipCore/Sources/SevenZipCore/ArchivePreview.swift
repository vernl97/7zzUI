//
//  ArchivePreview.swift
//  SevenZipCore
//
//  Bounds and row selection for the Quick Look archive preview.
//

import Foundation

/// One entry as the preview page needs it: only the fields it shows.
public struct ArchivePreviewEntry: Sendable, Equatable {
    public let index: Int
    public let path: String
    public let isDirectory: Bool
    public let isEncrypted: Bool
    public let size: UInt64?
    public let modificationDate: Date?

    public init(
        index: Int, path: String, isDirectory: Bool, isEncrypted: Bool, size: UInt64?,
        modificationDate: Date?
    ) {
        self.index = index
        self.path = path
        self.isDirectory = isDirectory
        self.isEncrypted = isEncrypted
        self.size = size
        self.modificationDate = modificationDate
    }
}

/// How many entries the preview shows and how it picks them.
public enum ArchivePreview {
    /// Enough to see what an archive is; a forty-thousand-row page helps
    /// nobody and costs the Finder a noticeable pause.
    public static let maximumRows = 500

    /// How many entries are ever sorted. Sorting every entry is the costly
    /// step, and a tar with millions of members would otherwise have the
    /// Quick Look process killed for time or memory before it showed a
    /// single row. Past this, rows come in archive order; below it, only
    /// the first `maximumRows` of the sorted order are ever selected.
    public static let maximumSorted = 20_000

    /// The entries to show, in path order.
    ///
    /// The wrapper materialises every entry up to `maximumSorted`, and above
    /// it only the first `maximumRows` in archive order. Below the cap this
    /// keeps the smallest paths with a bounded max-heap, comparing each new
    /// entry once against the current worst at the root; comparison is
    /// numeric and case-insensitive on NSStrings, with the archive index
    /// breaking ties so equal paths keep archive order, as a stable sort
    /// would.
    public static func visibleEntries(
        _ entries: [ArchivePreviewEntry], totalCount: Int
    ) -> [ArchivePreviewEntry] {
        guard totalCount <= maximumSorted else {
            return Array(entries.prefix(maximumRows))
        }
        let paths = entries.map(\.path)
        func isBefore(_ lhs: Int, _ rhs: Int) -> Bool {
            let comparison = (paths[lhs] as NSString).compare(
                paths[rhs], options: [.numeric, .caseInsensitive])
            return comparison == .orderedAscending
                || (comparison == .orderedSame && entries[lhs].index < entries[rhs].index)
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
