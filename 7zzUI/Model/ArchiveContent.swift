//
//  ArchiveContent.swift
//  7zzUI
//
//  Recognising an archive by its header when the extension says nothing.
//

import Foundation
import SevenZipKit

/// Signature sniffing over the engine's own format table.
///
/// Reads only the header bytes the signatures can live in, never the whole
/// file. Content that belongs to a document format that happens to share a
/// container header (Office Open XML, OpenDocument, EPUB, iWork, Sketch) is
/// left alone: renaming `report.docx` will not turn it into an archive.
nonisolated enum ArchiveContent {
    private struct Signature: Sendable {
        let offset: Int
        let bytes: Data
    }

    /// Upper bound on header bytes read from any file.
    private static let readLimit = 64 * 1024

    /// Extensions whose files often start with a generic archive header.
    private static let guardedExtensions: Set<String> = [
        "docx", "docm", "xlsx", "xlsm", "pptx", "pptm",
        "odt", "ods", "odp", "epub", "pages", "numbers", "key", "sketch",
    ]

    /// Built once from the engine: every non-empty signature except the PE
    /// pseudo-format's, which would classify every `.exe` and `.dll` as an
    /// archive. Extraction can still try those explicitly.
    private static let signatures: [Signature] = {
        var table: [Signature] = []
        for format in SevenZip.formats where format.name != "PE" {
            let offset = Int(format.signatureOffset)
            for data in format.signatures where !data.isEmpty {
                // MZ is the executable header; never sniff it as an archive.
                if offset == 0, data.starts(with: [0x4D, 0x5A]) { continue }
                table.append(Signature(offset: offset, bytes: data))
            }
        }
        return table
    }()

    /// How many header bytes are needed for every signature, capped at 64 KiB.
    private static let headerByteCount: Int = {
        let required = signatures.map { $0.offset + $0.bytes.count }.max() ?? 0
        return min(required, readLimit)
    }()

    /// Whether `url` is a regular file whose header carries a registered
    /// archive signature.
    static func hasArchiveSignature(at url: URL) -> Bool {
        guard !guardedExtensions.contains(url.pathExtension.lowercased()) else { return false }
        guard headerByteCount > 0 else { return false }

        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey]),
            values.isRegularFile == true, values.isDirectory != true
        else { return false }

        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }

        guard let header = try? handle.read(upToCount: headerByteCount), !header.isEmpty else {
            return false
        }

        for signature in signatures {
            let end = signature.offset + signature.bytes.count
            guard end <= header.count else { continue }
            if header.dropFirst(signature.offset).starts(with: signature.bytes) {
                return true
            }
        }
        return false
    }
}
