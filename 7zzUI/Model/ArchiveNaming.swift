//
//  ArchiveNaming.swift
//  7zzUI
//
//  Where an extraction lands and what a new archive is called.
//

import Foundation
import SevenZipCore
import SevenZipKit

nonisolated enum ArchiveNaming {
    /// Extensions a *drop* reads as "unpack me".
    ///
    /// Deliberately narrower than what the engine opens. The engine also
    /// claims `exe`, `swf`, `dat` and `bin` — it really can look inside a PE
    /// image — but someone dragging one of those onto an archiver means
    /// "compress this" far more often than "unpack this". The Extract command
    /// has no such filter: there, the engine decides.
    ///
    /// The list itself is shared with the Finder menu, which has to decide
    /// without the engine.
    static let droppedArchiveExtensions = ArchiveExtensions.dropped

    /// Everything the engine claims, asked rather than assumed.
    static let engineExtensions: Set<String> = Set(
        SevenZip.formats.flatMap(\.fileExtensions).map { $0.lowercased() })

    /// Whether a drop of this URL should extract rather than compress.
    static func looksLikeArchive(_ url: URL) -> Bool {
        guard !isDirectory(url) else { return false }
        return ArchiveExtensions.matches(url.lastPathComponent)
    }

    static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    /// `archive.tar.gz` → `archive`, `notes.2026.zip` → `notes.2026`.
    ///
    /// Two passes at most, and only over extensions the engine recognises, so
    /// a version number in the middle of a name survives.
    static func stem(of url: URL) -> String {
        ArchiveExtensions.stem(of: url.lastPathComponent, dropping: engineExtensions)
    }

    /// `url`, or `url 2`, `url 3`… — the first name nothing occupies.
    ///
    /// With `splitIntoVolumes` the name is also taken when `url.001` exists:
    /// split output never writes `url` itself, so checking only that let a
    /// second split run land on the first one's volumes, which the engine
    /// then refused as an update of a multivolume archive.
    static func unique(
        _ url: URL, splitIntoVolumes: Bool = false,
        isReserved: (URL) -> Bool = { _ in false }
    ) -> URL {
        let fileManager = FileManager.default
        func isTaken(_ candidate: URL) -> Bool {
            let firstVolume = candidate.appendingPathExtension("001")
            return fileManager.fileExists(atPath: candidate.path(percentEncoded: false))
                || splitIntoVolumes
                    && fileManager.fileExists(
                        atPath: firstVolume.path(percentEncoded: false))
                || isReserved(candidate)
                || splitIntoVolumes && isReserved(firstVolume)
        }
        guard isTaken(url) else { return url }

        let directory = url.deletingLastPathComponent()
        var ext = url.pathExtension
        var base = url.deletingPathExtension().lastPathComponent
        // `site 2.tar.gz`: the number belongs to the name, not between the
        // two extensions, where nothing would read the inner one any more.
        if !ext.isEmpty, (base as NSString).pathExtension.lowercased() == "tar" {
            ext = "\((base as NSString).pathExtension).\(ext)"
            base = (base as NSString).deletingPathExtension
        }
        for suffix in 2...999 {
            let name = ext.isEmpty ? "\(base) \(suffix)" : "\(base) \(suffix).\(ext)"
            let candidate = directory.appending(component: name)
            if !isTaken(candidate) {
                return candidate
            }
        }
        return directory.appending(component: "\(base) \(UUID().uuidString)")
    }

    struct ExtractionTarget: Equatable, Sendable {
        var destination: URL
        var result: URL
    }

    /// Where the contents of `archive` should go, given a writable `base`,
    /// along with the URL to reveal in Finder once extraction finishes.
    ///
    /// An archive with a single top-level entry unpacks straight into `base`:
    /// wrapping `project/` in a folder called `project` is the "double folder"
    /// everyone complains about. In that case `destination` is `base` while
    /// `result` is the unpacked item inside `base`, so revealing `result`
    /// highlights it inside `base` rather than opening `base`'s parent.
    /// Anything else gets a folder named after the archive, so a tarbomb
    /// cannot scatter forty files over the Desktop.
    ///
    /// The single-root shortcut is dropped when the name is already taken —
    /// merging into an existing tree is not something to do silently.
    static func extractionTarget(
        entries: [SZKArchiveEntry],
        archive: URL,
        in base: URL,
        alwaysIntoSubfolder: Bool = false,
        isReserved: (URL) -> Bool = { _ in false }
    ) -> ExtractionTarget {
        if !alwaysIntoSubfolder {
            if let root = soleRoot(of: entries.lazy.map(\.path)) {
                let item = base.appending(component: root)
                let occupied =
                    FileManager.default.fileExists(
                        atPath: item.path(percentEncoded: false))
                    || isReserved(item)
                if !occupied { return ExtractionTarget(destination: base, result: item) }
            }
        }
        let folder = unique(
            base.appending(component: stem(of: archive)), isReserved: isReserved)
        return ExtractionTarget(destination: folder, result: folder)
    }

    /// The first component every path starts with, or `nil` when there are
    /// several, or none. Stops at the second: a tarbomb is known by its
    /// first few entries.
    static func soleRoot(of paths: some Sequence<String>) -> String? {
        var root: Substring?
        for path in paths {
            // By byte, as the engine splits: `/` can start a longer Character.
            guard let component = path.utf8.split(separator: 47, maxSplits: 1).first.map(Substring.init)
            else { continue }
            if let root {
                if component != root { return nil }
            } else {
                root = component
            }
        }
        return root.map(String.init)
    }

    static func extractionDestination(
        entries: [SZKArchiveEntry],
        archive: URL,
        in base: URL,
        alwaysIntoSubfolder: Bool = false
    ) -> URL {
        extractionTarget(
            entries: entries, archive: archive, in: base,
            alwaysIntoSubfolder: alwaysIntoSubfolder
        ).destination
    }

    /// The paths a browser selection writes into its destination: each
    /// selected entry with the folder all of them share stripped, the way
    /// the engine places a selection.
    static func selectionRelativePaths(
        entries: [SZKArchiveEntry], indexes: IndexSet
    ) -> [String] {
        let selected = indexes.compactMap { index in
            entries.indices.contains(index) ? entries[index] : nil
        }
        let partsList = selected.map { archivePathParts($0.path) }
        guard var common = partsList.first.map({ Array($0.dropLast()) }) else { return [] }
        for parts in partsList.dropFirst() {
            let parent = parts.dropLast()
            var shared = 0
            while shared < common.count && shared < parent.count && common[shared] == parent[shared] {
                shared += 1
            }
            common = Array(common.prefix(shared))
            if common.isEmpty { break }
        }
        var paths: [String] = []
        var seen: Set<String> = []
        for parts in partsList where parts.count > common.count {
            let path = parts[common.count...].joined(separator: "/")
            if seen.insert(path).inserted { paths.append(path) }
        }
        return paths
    }

    private static func archivePathParts(_ path: String) -> [Substring] {
        path.split(separator: "/").filter { !$0.isEmpty && $0 != "." }
    }

    /// A suggested archive name for `sources`: the item's own name for one
    /// item, `Archive` for several.
    ///
    /// Only the shared extensions come off, as in the Finder menu's title for
    /// the same thing: `setup.exe` is a program being packed, not an archive
    /// being repacked, whatever the engine can open.
    static func suggestedArchiveName(for sources: [URL]) -> String {
        guard sources.count == 1, let only = sources.first else { return String(localized: "Archive") }
        return ArchiveExtensions.stem(of: only.lastPathComponent)
    }

    /// The folder new output should sit in: the deepest one every source is
    /// under, which for the usual case of a multiple selection in one window
    /// is simply that window's folder.
    static func commonParent(of urls: [URL]) -> URL? {
        guard var shared = urls.first?.deletingLastPathComponent().standardized.pathComponents
        else { return nil }

        for url in urls.dropFirst() {
            let other = url.deletingLastPathComponent().standardized.pathComponents
            let shorter = min(shared.count, other.count)
            var matching = 0
            while matching < shorter, shared[matching] == other[matching] { matching += 1 }
            shared = Array(shared.prefix(matching))
        }
        guard !shared.isEmpty else { return nil }
        return URL(filePath: NSString.path(withComponents: shared), directoryHint: .isDirectory)
    }
}
