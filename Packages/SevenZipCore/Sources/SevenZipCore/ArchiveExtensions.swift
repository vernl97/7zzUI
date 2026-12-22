//
//  ArchiveExtensions.swift
//  SevenZipCore
//
//  Which file names read as archives. Shared by the app, Finder extension,
//  and tests via `SevenZipCore` so menus and drops never disagree.
//

import Foundation

public nonisolated enum ArchiveExtensions {
    public static let dropped: Set<String> = [
        "7z", "zip", "zipx", "jar", "war", "apk", "ipa",
        "rar", "cbr", "cbz", "cb7", "cbt",
        "tar", "gz", "tgz", "bz2", "tbz", "tbz2", "xz", "txz", "zst", "tzst",
        "lzma", "lz", "lzh", "lha", "arj", "z", "taz",
        "cab", "cpio", "deb", "rpm", "xar", "wim", "swm", "esd",
        "iso", "udf", "squashfs", "sfs", "chm", "msi",
        "ar", "cramfs", "xip", "cpgz",
        "001",
    ]

    /// Whether a file of this name reads as an archive.
    public static func matches(_ name: String) -> Bool {
        dropped.contains((name as NSString).pathExtension.lowercased())
            || joinedName(ofFirstSplitPiece: name) != nil
    }

    /// `site.tgz.aa` → `site.tgz`. What `split` leaves when it cuts a file
    /// up — `.aa`, `.ab`… — and the first piece stands for the set, as `.001`
    /// does for 7-Zip's own volumes; the engine finds the rest. Only after an
    /// archive extension: `notes.aa` is nobody's archive.
    public static func joinedName(ofFirstSplitPiece name: String) -> String? {
        guard (name as NSString).pathExtension.lowercased() == "aa" else { return nil }
        let joined = (name as NSString).deletingPathExtension
        return dropped.contains((joined as NSString).pathExtension.lowercased()) ? joined : nil
    }

    /// `archive.tar.gz` → `archive`, `notes.2026.zip` → `notes.2026`.
    ///
    /// Two passes at most, so a version number in the middle of a name
    /// survives. `extra` carries the engine's broader list for the app; the
    /// Finder extension has only the shared drop extensions.
    public static func stem(of name: String, dropping extra: Set<String> = []) -> String {
        var name = joinedName(ofFirstSplitPiece: name) ?? name
        for _ in 0..<2 {
            let ext = (name as NSString).pathExtension.lowercased()
            guard !ext.isEmpty, dropped.contains(ext) || extra.contains(ext) else { break }
            let stripped = (name as NSString).deletingPathExtension
            guard !stripped.isEmpty else { break }
            name = stripped
        }
        return name
    }
}
