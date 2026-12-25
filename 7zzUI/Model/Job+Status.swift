//
//  Job+Status.swift
//  7zzUI
//
//  What the row says.
//

import Foundation
import SevenZipCore
import SevenZipKit

extension Job {
    // MARK: - What the row says

    /// Finished, but not with everything: entries skipped along the way.
    var finishedWithSkips: Bool {
        state == .finished && !(outcome?.entryErrors.isEmpty ?? true)
    }

    /// One line per skipped entry, for the row's tooltip.
    var skippedDetail: String? {
        guard let errors = outcome?.entryErrors, !errors.isEmpty else { return nil }
        let lines = errors.prefix(20).map { error in
            let name =
                (error.userInfo[NSFilePathErrorKey] as? String)
                .map { ($0 as NSString).lastPathComponent } ?? "?"
            return "\(name): \(error.archiveDescription.lowercased())"
        }
        let more = errors.count > 20 ? ["\u{2026}"] : []
        return (lines + more).joined(separator: "\n")
    }

    var statusLine: String {
        switch state {
        case .waiting:
            return note ?? String(localized: "Waiting")
        case .running:
            if let note { return note }
            var parts: [String] = []
            if totalBytes > 0 {
                parts.append(String(localized: "\(Display.bytes(completedBytes)) of \(Display.bytes(totalBytes))"))
            } else if completedBytes > 0 {
                parts.append(Display.bytes(completedBytes))
            }
            if let bytesPerSecond, bytesPerSecond > 0 {
                parts.append(Display.rate(bytesPerSecond))
            }
            if let secondsRemaining {
                parts.append(Display.remaining(secondsRemaining))
            }
            if parts.isEmpty {
                parts.append(
                    isExtraction || isTest ? String(localized: "Reading the archive") : String(localized: "Scanning"))
            }
            return parts.joined(separator: " · ")
        case .paused:
            if totalBytes > 0 {
                return
                    "\(String(localized: "Paused")) · \(String(localized: "\(Display.bytes(completedBytes)) of \(Display.bytes(totalBytes))"))"
            }
            if archiveSize > 0, archiveBytesRead > 0 {
                return
                    "\(String(localized: "Paused")) · \(String(localized: "\(Display.bytes(archiveBytesRead)) of \(Display.bytes(archiveSize))"))"
            }
            return String(localized: "Paused")
        case .finished:
            if let testVerdict { return testVerdict.summary }
            guard let outcome else { return String(localized: "Done") }
            var parts = [Display.count(outcome.files, .file)]
            if outcome.folders > 0 {
                parts.append(Display.count(outcome.folders, .folder))
            }
            if !outcome.entryErrors.isEmpty {
                parts.append(String(localized: "\(outcome.entryErrors.count) skipped"))
            }
            return parts.joined(separator: " · ")
        case .failed:
            var parts = [failure?.archiveDescription ?? String(localized: "Failed")]
            // Most of a damaged archive may well be there.
            if let outcome, outcome.files > 0, !outcome.entryErrors.isEmpty {
                parts.append(Display.count(outcome.files, .file))
                parts.append(String(localized: "\(outcome.entryErrors.count) skipped"))
            }
            return parts.joined(separator: " · ")
        case .cancelled:
            return String(localized: "Cancelled")
        }
    }
}
