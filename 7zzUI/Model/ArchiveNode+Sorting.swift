import Foundation

nonisolated extension ArchiveNode {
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
        if comparator.keyPath == \ArchiveNode.kindDescription {
            return kindComparison(for: comparator)
        }
        if let hit = branch(\ArchiveNode.sortSize, { $0.sortSize }) { return hit }
        if let hit = branch(\ArchiveNode.sortPackedSize, { $0.sortPackedSize }) { return hit }
        if let hit = branch(\ArchiveNode.sortRatio, { $0.sortRatio }) { return hit }
        if let hit = branch(\ArchiveNode.sortModified, { $0.sortModified }) { return hit }
        if let hit = branch(\ArchiveNode.sortChecksum, { $0.sortChecksum }) { return hit }
        if let hit = branch(\ArchiveNode.sortPermissions, { $0.sortPermissions }) { return hit }
        // Anything else (optionals): its own comparison.
        return { comparator.compare($0, $1) }
    }

    /// Kind descriptions are synthesised from the extension through a locked
    /// cache, so the selected kind comparator is recognised by equality and
    /// resolved through a per-sort extension table: one cache lookup per
    /// extension, never per comparison.
    private static func kindComparison(
        for comparator: KeyPathComparator<ArchiveNode>
    ) -> (ArchiveNode, ArchiveNode) -> ComparisonResult {
        let forward = KeyPathComparator(\ArchiveNode.kindDescription, comparator: .localizedStandard)
        let reverse = KeyPathComparator(
            \ArchiveNode.kindDescription, comparator: .localizedStandard, order: .reverse)
        guard comparator == forward || comparator == reverse else {
            return { comparator.compare($0, $1) }
        }
        let isReverse = comparator == reverse
        var kindsByExtension: [String: String] = [:]
        func kind(of node: ArchiveNode) -> String {
            if node.isDirectory || node.isSymbolicLink { return node.kindDescription }
            let ext = node.lowercasedFileExtension
            if ext.isEmpty { return node.kindDescription }
            if let cached = kindsByExtension[ext] { return cached }
            let kind = node.kindDescription
            kindsByExtension[ext] = kind
            return kind
        }
        return { a, b in
            let kindA = kind(of: a)
            let kindB = kind(of: b)
            let result = finderCompare(kindA, kindB) {
                kindA.localizedStandardCompare(kindB)
            }
            return applyingOrder(isReverse, result)
        }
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
