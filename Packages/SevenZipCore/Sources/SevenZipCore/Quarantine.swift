//
//  Quarantine.swift
//  SevenZipCore
//
//  Passing on the quarantine attribute a downloaded archive carries.
//

import Darwin
import Foundation

/// The quarantine flag macOS puts on downloaded files: read from an archive
/// and copied onto what an extraction writes, without following symlinks.
public nonisolated enum Quarantine {
    /// The quarantine property dictionary, kept as Foundation returned it.
    ///
    /// `@unchecked Sendable`: the values are immutable property-list objects
    /// (strings, dates, URLs, numbers) created by Foundation.
    public struct Properties: @unchecked Sendable, Equatable {
        public let raw: [String: Any]

        public init(raw: [String: Any]) {
            self.raw = raw
        }

        public static func == (lhs: Properties, rhs: Properties) -> Bool {
            NSDictionary(dictionary: lhs.raw).isEqual(to: rhs.raw)
        }
    }

    /// The quarantine properties on `url`, if it is quarantined.
    public static func properties(of url: URL) -> Properties? {
        guard let raw = try? url.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties,
            !raw.isEmpty
        else { return nil }
        return Properties(raw: raw)
    }

    /// Copies `properties` onto `url` and everything below it. Symbolic links
    /// are left alone and never followed; a filesystem or sandbox refusal is
    /// not an extraction error.
    public static func apply(_ properties: Properties, to url: URL) {
        apply(properties, to: [url])
    }

    /// As above, for several files and folders at once.
    public static func apply(_ properties: Properties, to urls: [URL]) {
        walk(urls, descending: true) { stamp(properties, onto: $0) }
    }

    /// Copies `properties` onto each of `urls` alone, for folders whose
    /// contents the caller accounts for item by item.
    public static func applyDirect(_ properties: Properties, to urls: [URL]) {
        walk(urls, descending: false) { stamp(properties, onto: $0) }
    }

    /// Hands `body` everything at and below `urls` but symbolic links, a batch
    /// at a time. `fts` keeps its own stack, so depth costs no recursion.
    private static func walk(_ urls: [URL], descending: Bool, _ body: ([URL]) -> Void) {
        guard !urls.isEmpty else { return }
        var roots = urls.map { strdup($0.path(percentEncoded: false)) } + [nil]
        defer { roots.forEach { free($0) } }
        guard let tree = fts_open(&roots, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return }
        defer { fts_close(tree) }
        var batch: [URL] = []
        while let entry = fts_read(tree) {
            let kind = Int32(entry.pointee.fts_info)
            guard kind == FTS_D || kind == FTS_F || kind == FTS_DEFAULT else { continue }
            if !descending { fts_set(tree, entry, FTS_SKIP) }
            batch.append(
                URL(
                    fileURLWithFileSystemRepresentation: entry.pointee.fts_path,
                    isDirectory: kind == FTS_D, relativeTo: nil))
            if batch.count == batchSize {
                body(batch)
                batch.removeAll(keepingCapacity: true)
            }
        }
        body(batch)
    }

    private static let batchSize = 4096

    /// Several files at a time, since each one waits on the system. Not with
    /// `setxattr`, which would be quicker: the sandbox refuses this attribute
    /// to it, so nothing would be stamped at all.
    private static func stamp(_ properties: Properties, onto urls: [URL]) {
        let width = min(urls.count, ProcessInfo.processInfo.activeProcessorCount, 8)
        guard width > 0 else { return }
        DispatchQueue.concurrentPerform(iterations: width) { worker in
            var values = URLResourceValues()
            values.quarantineProperties = properties.raw
            for position in stride(from: worker, to: urls.count, by: width) {
                var target = urls[position]
                try? target.setResourceValues(values)
            }
        }
    }
}
