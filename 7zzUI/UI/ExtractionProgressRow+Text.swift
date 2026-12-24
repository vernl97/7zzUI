//
//  ExtractionProgressRow+Text.swift
//  7zzUI
//
//  The sentences a progress row says, extracted, skipped and finished.
//

import AppKit
import Foundation
import SevenZipCore

extension ExtractionProgressRow {
    var isSelection: Bool {
        if case .extractEntries(let selection) = job.request { return selection.indexes != nil }
        return false
    }

    var problemMessage: String {
        if job.isCompression {
            return job.state == .failed
                ? String(localized: "“\(job.title)” couldn’t be created.")
                : String(localized: "Not all of “\(job.title)” could be archived.")
        }
        if job.state == .failed {
            return isSelection
                ? String(localized: "\(job.title) couldn’t be extracted.")
                : String(localized: "“\(job.title)” couldn’t be extracted.")
        }
        return isSelection
            ? String(localized: "Not all of \(job.title) could be extracted.")
            : String(localized: "Not all of “\(job.title)” could be extracted.")
    }

    /// The engine's reason for a failure; for skips, which entries and why.
    var problemReason: String {
        if job.state == .failed {
            return [job.statusLine, job.skippedDetail].compactMap(\.self).joined(separator: "\n")
        }
        return job.skippedDetail ?? job.statusLine
    }

    /// "Extracting “Photos.zip” to “Downloads”", the way the Finder says
    /// "Copying … to …". The folder is only known once the job has started.
    ///
    /// Like the Finder, only the archive's name is shortened when the line
    /// is too long — "Extracting “docker-back…11-28.tar.gz” to “Projects”" —
    /// so the sentence and the target folder stay readable. Plain middle
    /// truncation of the whole line cut out "to" and the folder instead.
    func headline(fitting width: CGFloat?) -> String {
        let full = headline(name: job.title)
        guard let width, width > 0 else { return full }
        // The label is `.subheadline`; measure with that style's font so the
        // fit still holds when the system text size is larger than default.
        let font = NSFont.preferredFont(forTextStyle: .subheadline)
        func fits(_ text: String) -> Bool {
            (text as NSString).size(withAttributes: [.font: font]).width <= width
        }
        if fits(full) { return full }

        let name = Array(job.title)
        var low = 1
        var high = name.count - 1
        var best: String?
        while low <= high {
            let keep = (low + high) / 2
            let head = String(name.prefix((keep + 1) / 2))
            let tail = String(name.suffix(keep / 2))
            let candidate = headline(name: head + "…" + tail)
            if fits(candidate) {
                best = candidate
                low = keep + 1
            } else {
                high = keep - 1
            }
        }
        // Even one character each side doesn't fit: let Text truncate.
        return best ?? full
    }

    private func headline(name: String) -> String {
        guard let folder = job.destinationFolder?.lastPathComponent else {
            if job.isCompression { return String(localized: "Compressing “\(name)”") }
            return isSelection
                ? String(localized: "Extracting \(name)")
                : String(localized: "Extracting “\(name)”")
        }
        if job.isCompression {
            return String(localized: "Compressing “\(name)” to “\(folder)”")
        }
        return isSelection
            ? String(localized: "Extracting \(name) to “\(folder)”")
            : String(localized: "Extracting “\(name)” to “\(folder)”")
    }

    /// "48 MB of 120 MB - About 10 seconds": the Finder's line, with
    /// its plain hyphen, and never the speed the main window's rows add.
    var detail: String {
        guard job.state == .running || job.state == .paused, job.note == nil else {
            return job.statusLine
        }
        let amount: String
        if job.totalBytes > 0 {
            amount = String(localized: "\(Display.bytes(job.completedBytes)) of \(Display.bytes(job.totalBytes))")
        } else if job.archiveSize > 0, job.archiveBytesRead > 0 {
            // A gzip or xz stream doesn't say how big it unpacks to, so the
            // amount, like the bar and the time left, is how much of the
            // archive has been read.
            amount = String(localized: "\(Display.bytes(job.archiveBytesRead)) of \(Display.bytes(job.archiveSize))")
        } else if job.completedBytes > 0 {
            let bytes = Display.bytes(job.completedBytes)
            return job.state == .paused ? String(localized: "\(bytes) - Paused") : bytes
        } else {
            return job.statusLine
        }
        if job.state == .paused {
            return String(localized: "\(amount) - Paused")
        }
        guard let secondsRemaining = job.secondsRemaining else { return amount }
        // The Finder's own words, "- Ungefähr 8 Minuten": the main window's
        // "noch etwa 8 Minuten", capitalised, read as a different app.
        return String(localized: "\(amount) - \(Display.approximately(secondsRemaining))")
    }
}
