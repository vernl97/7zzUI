//
//  Quarantine.swift
//  7zzUI
//
//  Passing on the quarantine attribute a downloaded archive carries.
//

import Darwin
import Foundation

/// The quarantine flag macOS puts on downloaded files: read from an archive
/// and copied onto what an extraction writes, without following symlinks.
///
/// Uses Foundation's quarantine resource property rather than raw xattrs:
/// the sandbox refuses `setxattr` on `com.apple.quarantine`, while
/// LaunchServices mediates the public property for the app.
nonisolated enum Quarantine {
    /// The quarantine property dictionary, kept as Foundation returned it.
    ///
    /// `@unchecked Sendable`: the values are immutable property-list objects
    /// (strings, dates, URLs, numbers) created by Foundation.
    struct Properties: @unchecked Sendable, Equatable {
        let raw: [String: Any]

        static func == (lhs: Properties, rhs: Properties) -> Bool {
            NSDictionary(dictionary: lhs.raw).isEqual(to: rhs.raw)
        }
    }

    /// The quarantine properties on `url`, if it is quarantined.
    static func properties(of url: URL) -> Properties? {
        guard let raw = try? url.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties,
            !raw.isEmpty
        else { return nil }
        return Properties(raw: raw)
    }

    /// Copies `properties` onto `url` and everything below it. Symbolic links
    /// are left alone and never followed; a filesystem or sandbox refusal is
    /// not an extraction error.
    static func apply(_ properties: Properties, to url: URL) {
        applyEverywhere(properties, to: url, recursive: true)
    }

    /// Copies `properties` onto `url` alone, for a folder whose contents the
    /// caller accounts for item by item.
    static func applyDirect(_ properties: Properties, to url: URL) {
        applyEverywhere(properties, to: url, recursive: false)
    }

    private static func applyEverywhere(_ properties: Properties, to url: URL, recursive: Bool) {
        let path = url.path(percentEncoded: false)
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        let kind = info.st_mode & mode_t(S_IFMT)
        guard kind != mode_t(S_IFLNK) else { return }
        var values = URLResourceValues()
        values.quarantineProperties = properties.raw
        var target = url
        try? target.setResourceValues(values)
        guard recursive, kind == mode_t(S_IFDIR),
            let children = try? FileManager.default.contentsOfDirectory(atPath: path)
        else { return }
        for child in children {
            applyEverywhere(properties, to: url.appendingPathComponent(child), recursive: true)
        }
    }
}
