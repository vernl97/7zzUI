//
//  ArchiveNode.swift
//  7zzUI
//
//  One row of the browser: an entry, or a folder the archive implies.
//

import Foundation
import SevenZipKit
import UniformTypeIdentifiers

/// One row of the browser: an entry, or a folder the archive implies.
///
/// A class, because a table row needs stable identity and a folder needs to point at
/// its children without copying them. All but `children` is fixed at build time.
nonisolated final class ArchiveNode: Identifiable, @unchecked Sendable {
    /// Unique within one tree, and nothing more.
    let id: Int
    let name: String
    /// '/'-joined path from the archive root, normalised. What search shows.
    let path: String
    let isDirectory: Bool
    /// The archive's own entry. `nil` for a folder only implied by its paths.
    let record: EntryRecord?
    var children: [ArchiveNode] = []

    /// A folder's figures cover everything beneath it.
    var size: UInt64?
    var packedSize: UInt64?
    /// Files beneath a folder, recursively; 1 for a file.
    var fileCount = 0

    /// `name` folded once at build (case and accents removed): searching is then a
    /// substring test, not a Foundation folding of both sides per node.
    let searchName: String
    /// Lowercased extension after the last dot, by `NSString.pathExtension`'s rule.
    let lowercasedFileExtension: String

    /// Descendants in the tree's depth-first `allNodes`, one contiguous range.
    var subtreeRange: Range<Int> = 0..<0
    /// Holding folder, weak (the tree owns nodes via `children`); root reads nil.
    weak var parent: ArchiveNode?

    init(id: Int, name: String, path: String, isDirectory: Bool, record: EntryRecord?) {
        self.id = id
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.record = record
        searchName = Self.foldedSearchString(name)
        lowercasedFileExtension = Self.lowercasedExtension(of: name)
    }

    var isEncrypted: Bool { record?.isEncrypted ?? false }
    var isSymbolicLink: Bool { record?.isSymbolicLink ?? false }
    var modified: Date? { record?.modified }
    var method: String { record?.method ?? "" }
    var checksum: UInt32? { record?.checksum }
    var posixPermissions: UInt16? { record?.posixPermissions }

    /// `packed / size`; `nil` when either is unknown or the node is empty.
    var ratio: Double? {
        guard let size, let packedSize, size > 0 else { return nil }
        return Double(packedSize) / Double(size)
    }

    /// Table outline: `nil` makes a leaf, `[]` an empty folder.
    var outlineChildren: [ArchiveNode]? { isDirectory ? children : nil }

    /// The node and everything below it, depth first, iteratively.
    var subtree: [ArchiveNode] {
        var result: [ArchiveNode] = []
        if !subtreeRange.isEmpty { result.reserveCapacity(subtreeRange.count) }
        var stack: [ArchiveNode] = [self]
        while let node = stack.popLast() {
            result.append(node)
            for child in node.children.reversed() {
                stack.append(child)
            }
        }
        return result
    }

    // MARK: - Build-time folding
    /// Search folding for `searchName` and (once) the query. ASCII is plain
    /// lowercasing; other text takes Foundation folding, so `Résumé` finds `resume`.
    static func foldedSearchString(_ value: String) -> String {
        var hasUppercase = false
        for byte in value.utf8 {
            if byte >= 128 {
                return value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
            }
            if byte >= 65 && byte <= 90 { hasUppercase = true }
        }
        return hasUppercase ? value.lowercased() : value
    }

    /// `NSString.pathExtension` of one name, lowercased: after the last dot of the
    /// last component, unless that component is all dots before it (`.hidden`, `..txt`).
    static func lowercasedExtension(of name: String) -> String {
        let utf8 = name.utf8
        var index = utf8.endIndex
        var dot: String.Index?
        while index > utf8.startIndex {
            index = utf8.index(before: index)
            if utf8[index] == 46 {
                dot = index
                break
            }
            if utf8[index] == 47 { return "" }
        }
        guard let dot, dot > utf8.startIndex else { return "" }
        let start = utf8.index(after: dot)
        guard start < utf8.endIndex else { return "" }
        var prefix = dot
        while true {
            prefix = utf8.index(before: prefix)
            let byte = utf8[prefix]
            if byte != 46 && byte != 47 { break }
            if byte == 47 || prefix == utf8.startIndex { return "" }
        }
        return String(name[start..<utf8.endIndex]).lowercased()
    }

    // MARK: Sort keys — Table sorts via key paths to Comparable values; unknown first.
    var sortSize: UInt64 { size ?? 0 }
    var sortPackedSize: UInt64 { packedSize ?? 0 }
    var sortRatio: Double { ratio ?? -1 }
    var sortModified: Date { modified ?? .distantPast }
    var sortChecksum: UInt32 { checksum ?? 0 }
    var sortPermissions: UInt16 { posixPermissions ?? 0 }

    // MARK: - Fast comparators
    // `sorted(using:)` dispatches through an existential per comparison; these
    // replace it once per sort with concrete closures, Foundation kept otherwise.
    static func nameLessThan(_ a: ArchiveNode, _ b: ArchiveNode) -> Bool {
        finderCompare(a.name, b.name, { a.name.localizedStandardCompare(b.name) }) == .orderedAscending
    }

    static func pathLessThan(_ a: ArchiveNode, _ b: ArchiveNode) -> Bool {
        finderCompare(a.path, b.path, { a.path.localizedStandardCompare(b.path) }) == .orderedAscending
    }

    /// One concrete less-than closure for a comparator list, applied in order.
    static func makeLessThan(comparators: [KeyPathComparator<ArchiveNode>]) -> (ArchiveNode, ArchiveNode) -> Bool {
        guard !comparators.isEmpty else { return nameLessThan }
        let comparisons = comparators.map { comparison(for: $0) }
        if comparisons.count == 1 { return { comparisons[0]($0, $1) == .orderedAscending } }
        return { a, b in
            for compare in comparisons {
                let result = compare(a, b)
                if result != .orderedSame { return result == .orderedAscending }
            }
            return false
        }
    }

    private static func comparison(for comparator: KeyPathComparator<ArchiveNode>)
        -> (ArchiveNode, ArchiveNode) -> ComparisonResult
    {
        let reverse = comparator.order == .reverse
        func branch<T: Comparable>(_ keyPath: KeyPath<ArchiveNode, T>, _ value: @escaping (ArchiveNode) -> T)
            -> ((ArchiveNode, ArchiveNode) -> ComparisonResult)?
        {
            guard comparator.keyPath == keyPath else { return nil }
            return { applyingOrder(reverse, compareComparable(value($0), value($1))) }
        }
        if comparator.keyPath == \ArchiveNode.name {
            return stringComparison(for: comparator, value: { $0.name }, makeNode: { sentinel(name: $0, path: $0) })
        }
        if comparator.keyPath == \ArchiveNode.path {
            return stringComparison(for: comparator, value: { $0.path }, makeNode: { sentinel(name: $0, path: $0) })
        }
        if comparator.keyPath == \ArchiveNode.method {
            return stringComparison(
                for: comparator, value: { $0.method }, makeNode: { sentinel(name: "x", path: "x", method: $0) })
        }
        if let hit = branch(\ArchiveNode.sortSize, { $0.sortSize }) { return hit }
        if let hit = branch(\ArchiveNode.sortPackedSize, { $0.sortPackedSize }) { return hit }
        if let hit = branch(\ArchiveNode.sortRatio, { $0.sortRatio }) { return hit }
        if let hit = branch(\ArchiveNode.sortModified, { $0.sortModified }) { return hit }
        if let hit = branch(\ArchiveNode.sortChecksum, { $0.sortChecksum }) { return hit }
        if let hit = branch(\ArchiveNode.sortPermissions, { $0.sortPermissions }) { return hit }
        // Anything else (optionals, kind descriptions): its own comparison.
        return { comparator.compare($0, $1) }
    }

    /// String-key-path comparison. Foundation does not expose which string
    /// comparator a `KeyPathComparator` carries, so it is probed: only the
    /// numeric-aware, case-insensitive Finder ordering takes the fast path, and
    /// undecided pairs fall back to the comparator itself.
    private static func stringComparison(
        for comparator: KeyPathComparator<ArchiveNode>, value: @escaping (ArchiveNode) -> String,
        makeNode: (String) -> ArchiveNode
    ) -> (ArchiveNode, ArchiveNode) -> ComparisonResult {
        let reverse = comparator.order == .reverse
        guard isStandardNumeric(comparator, makeNode: makeNode) else { return { comparator.compare($0, $1) } }
        // `compare` already applies the order; un-applying here lets the outer
        // closure apply it once, to fast and slow results alike. The fallback
        // stays a closure so the fast path never pays for it.
        return { a, b in
            let result = finderCompare(value(a), value(b)) {
                applyingOrder(reverse, comparator.compare(a, b))
            }
            return applyingOrder(reverse, result)
        }
    }

    private static func isStandardNumeric(
        _ comparator: KeyPathComparator<ArchiveNode>, makeNode: (String) -> ArchiveNode
    ) -> Bool {
        let reverse = comparator.order == .reverse
        return applyingOrder(reverse, comparator.compare(makeNode("file2"), makeNode("file10"))) == .orderedAscending
            && applyingOrder(reverse, comparator.compare(makeNode("a"), makeNode("B"))) == .orderedAscending
    }

    private static func sentinel(name: String, path: String, method: String? = nil) -> ArchiveNode {
        return ArchiveNode(
            id: -1, name: name, path: path, isDirectory: false,
            record: method.map { EntryRecord(index: 0, path: path, method: $0) })
    }

    private static func applyingOrder(_ reverse: Bool, _ result: ComparisonResult) -> ComparisonResult {
        guard reverse, result != .orderedSame else { return result }
        return result == .orderedAscending ? .orderedDescending : .orderedAscending
    }

    private static func compareComparable<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        if a < b { return .orderedAscending }
        return a > b ? .orderedDescending : .orderedSame
    }

    /// The digit run at `start`: significand start, run end, leading zeros, length.
    /// ASCII ranges are spelled out at each site (per-byte helper calls dominate unoptimised builds).
    private static func digitRun(_ utf8: String.UTF8View, _ start: String.Index)
        -> (significand: String.Index, end: String.Index, zeros: Int, length: Int)
    {
        var significand = start
        var zeros = 0
        while significand < utf8.endIndex && utf8[significand] == 48 {
            (zeros, significand) = (zeros + 1, utf8.index(after: significand))
        }
        var end = significand
        var length = 0
        while end < utf8.endIndex && utf8[end] >= 48 && utf8[end] <= 57 {
            (length, end) = (length + 1, utf8.index(after: end))
        }
        return (significand, end, zeros, length)
    }

    /// Whether the suffix from `start` holds an alphanumeric, `nil` on non-ASCII.
    private static func alphanumericSuffix(_ utf8: String.UTF8View, from start: String.Index) -> Bool? {
        var index = start
        while index < utf8.endIndex {
            let byte = utf8[index]
            if byte >= 128 { return nil }
            if (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) { return true }
            index = utf8.index(after: index)
        }
        return false
    }

    /// The Finder ordering for aligned ASCII names: letters case-insensitively (lowercase
    /// first on case-only differences, as Foundation orders them), digit runs as numbers.
    /// Pairs it cannot decide exactly — non-ASCII, a digit run facing a letter, punctuation
    /// mismatch, unequal leading zeros on equal numbers — go to `fallback`, the exact
    /// comparison. Scanning UTF-8 bytes is safe: non-ASCII bytes are all >= 128.
    private static func finderCompare(
        _ stringA: String, _ stringB: String, _ fallback: () -> ComparisonResult
    ) -> ComparisonResult {
        let utf8A = stringA.utf8
        let utf8B = stringB.utf8
        var i = utf8A.startIndex
        var j = utf8B.startIndex
        var caseResult: ComparisonResult?
        while i < utf8A.endIndex && j < utf8B.endIndex {
            let ca = utf8A[i]
            let cb = utf8B[j]
            if ca >= 128 || cb >= 128 { return fallback() }
            if ca >= 48 && ca <= 57 && cb >= 48 && cb <= 57 {
                let runA = digitRun(utf8A, i)
                let runB = digitRun(utf8B, j)
                if runA.length != runB.length {
                    return runA.length < runB.length ? .orderedAscending : .orderedDescending
                }
                var x = runA.significand
                var y = runB.significand
                var remaining = runA.length
                while remaining > 0 {
                    if utf8A[x] != utf8B[y] {
                        return utf8A[x] < utf8B[y] ? .orderedAscending : .orderedDescending
                    }
                    (x, y, remaining) = (utf8A.index(after: x), utf8B.index(after: y), remaining - 1)
                }
                if runA.zeros != runB.zeros { return fallback() }
                (i, j) = (runA.end, runB.end)
                continue
            }
            if (ca >= 65 && ca <= 90 || ca >= 97 && ca <= 122) && (cb >= 65 && cb <= 90 || cb >= 97 && cb <= 122) {
                let la = ca >= 65 && ca <= 90 ? ca + 32 : ca
                let lb = cb >= 65 && cb <= 90 ? cb + 32 : cb
                if la != lb { return la < lb ? .orderedAscending : .orderedDescending }
                if ca != cb && caseResult == nil { caseResult = ca >= 97 ? .orderedAscending : .orderedDescending }
                (i, j) = (utf8A.index(after: i), utf8B.index(after: j))
                continue
            }
            if ca == cb {
                (i, j) = (utf8A.index(after: i), utf8B.index(after: j))
                continue
            }
            return fallback()
        }
        if i == utf8A.endIndex && j == utf8B.endIndex { return caseResult ?? .orderedSame }
        return i == utf8A.endIndex
            ? (alphanumericSuffix(utf8B, from: j) == true ? .orderedAscending : fallback())
            : (alphanumericSuffix(utf8A, from: i) == true ? .orderedDescending : fallback())
    }
}
