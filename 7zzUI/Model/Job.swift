//
//  Job.swift
//  7zzUI
//
//  One queued operation and its live state.
//

import AppKit
import Foundation
import Observation
import SevenZipKit

nonisolated struct CompressionRequest: Sendable {
    var sources: [URL]
    var output: URL
    var formatName: String
    var profile: CompressionProfile
    var password: String?
    var encryptsHeader: Bool
    /// Split into volumes of this many bytes; 0 for one file.
    var volumeSize: UInt64 = 0
    var excludedNames: [String] = []
    var storesSymbolicLinks = true
    var storesHardLinks = true
    /// The person chose this name in the save panel and confirmed replacing
    /// the file already there. Without it a taken name steps aside instead.
    var replacesExisting = false
}

/// Entries picked in a browser window, out of an archive it already has
/// open — which may be one nested inside another and have no file of its own
/// to reopen.
nonisolated struct EntrySelection: Sendable {
    var archive: Archive
    /// The archive's name as the browser shows it.
    var archiveName: String
    /// `nil` for everything.
    var indexes: IndexSet?
    /// The folder the entries go into.
    var destination: URL
    var password: String?
    /// What the queue row says.
    var title: String
    /// The file a remembered password is keyed to: the browser's own
    /// archive. `nil` for one inside another, which has no path of its own
    /// worth keying a password to.
    var keychainURL: URL? = nil
}

/// Where an extraction lands, when the person chose that rather than leaving
/// it to Settings. The Finder menu offers these as separate items.
nonisolated enum ExtractPlacement: Sendable {
    /// Whatever Settings say.
    case preference
    /// Beside the archive; a lone top-level folder is not wrapped in another.
    case beside
    /// Beside the archive, always in a folder named after it.
    case besideInFolder
    /// Ask for the folder.
    case ask
}

nonisolated enum JobRequest: Sendable {
    case extract(archive: URL, placement: ExtractPlacement = .preference, fromFinder: Bool = false)
    case extractEntries(EntrySelection)
    case compress(CompressionRequest)
    /// Decode everything, write nothing, report what was found.
    case test(archive: URL)
}

@MainActor @Observable
final class Job: Identifiable {
    enum State: Equatable {
        case waiting
        case running
        case paused
        case finished
        case failed
        case cancelled
    }

    let id = UUID()
    let request: JobRequest
    /// The archive being read, or the archive being written.
    let title: String
    let pauseGate = PauseGate()

    private(set) var state: State = .waiting
    var totalBytes: UInt64 = 0
    var completedBytes: UInt64 = 0
    /// How far through the archive file the engine has read, and its size.
    /// gzip never says how big it unpacks to, so for a `.tar.gz` these drive
    /// the bar and the time left instead.
    var archiveBytesRead: UInt64 = 0
    var archiveSize: UInt64 = 0
    var currentPath = ""
    private(set) var bytesPerSecond: Double?
    private(set) var secondsRemaining: TimeInterval?

    /// The folder an extraction writes into, once the queue has settled it —
    /// the progress window names it the way the Finder names a copy's target.
    var destinationFolder: URL?
    /// Set when the job ends: the folder written to, or the archive created.
    var resultURL: URL?
    var outcome: ArchiveOutcome?
    var failure: (any Error)?
    /// Filled in while waiting, e.g. "Asking for a password".
    var note: String?

    private var rate = RateEstimate()
    private var archiveRate = RateEstimate()
    fileprivate var task: Task<Void, Never>?

    init(_ request: JobRequest) {
        self.request = request
        switch request {
        case .extract(let archive, _, _):
            title = archive.lastPathComponent
        case .extractEntries(let selection):
            title = selection.title
        case .compress(let compression):
            title = compression.output.lastPathComponent
        case .test(let archive):
            title = archive.lastPathComponent
        }
    }

    var isExtraction: Bool {
        switch request {
        case .extract, .extractEntries: true
        case .compress, .test: false
        }
    }

    var isTest: Bool {
        if case .test = request { return true }
        return false
    }

    /// Set when a test finishes, healthy or not.
    var testReport: TestReport?

    /// The archive file a browser can open for this job, if there is one.
    var browsableArchive: URL? {
        switch request {
        case .extract(let archive, _, _), .test(let archive): archive
        default: nil
        }
    }

    /// Whether finishing this job should open Finder when "Show in Finder" is
    /// enabled. Tests produce no file; extractions started from the Finder that
    /// land beside the archive are already in the folder the person is looking
    /// at, so only a different destination warrants opening another window.
    /// Extractions started inside 7zzUI always reveal when enabled.
    var shouldRevealWhenDone: Bool {
        switch request {
        case .test:
            return false
        case .compress, .extractEntries:
            return true
        case .extract(let archive, _, let fromFinder):
            guard fromFinder, let destinationFolder else { return true }
            return !Self.sameFolder(destinationFolder, archive.deletingLastPathComponent())
        }
    }

    private static func sameFolder(_ a: URL, _ b: URL) -> Bool {
        a.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            == b.resolvingSymlinksInPath().standardizedFileURL.pathComponents
    }

    /// Shows the result in Finder. Entries picked in a browser land straight
    /// in an existing folder, so that folder is opened rather than selected
    /// in its parent; everything else gets a folder or archive of its own,
    /// which is selected where it was made.
    func revealResult() {
        guard let resultURL else { return }
        if case .extractEntries(let selection) = request, selection.indexes != nil {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: resultURL.path(percentEncoded: false))
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([resultURL])
        }
    }

    var isPaused: Bool { state == .paused }
    var canPause: Bool { isExtraction && (state == .running || state == .paused) }

    var isFinished: Bool {
        state == .finished || state == .failed || state == .cancelled
    }

    /// 0…1, or `nil` while the engine has not said how much work there is.
    var fractionCompleted: Double? {
        if totalBytes > 0 {
            return min(1, Double(completedBytes) / Double(totalBytes))
        }
        if archiveSize > 0, archiveBytesRead > 0 {
            return min(1, Double(archiveBytesRead) / Double(archiveSize))
        }
        return nil
    }

    // MARK: - Transitions, all driven by JobQueue

    // Invariants: debug-only asserts, so tests and Debug builds stop at an
    // illegal transition instead of drawing a row in a state it can't be in.

    func begin() {
        assert(state == .waiting, "Job.begin from \(state); only a waiting job starts")
        state = .running
        note = nil
        rate = RateEstimate()
        archiveRate = RateEstimate()
    }

    func record(_ progress: ArchiveProgress) {
        // Updates travel as separate main-actor tasks, so one can land after
        // finish() or fail() and would put a stale file name or "time
        // remaining" back on a row that is done.
        guard state == .running else { return }
        totalBytes = progress.totalBytes
        completedBytes = progress.completedBytes
        currentPath = progress.currentPath
        archiveBytesRead = progress.archiveBytesRead
        archiveSize = progress.archiveSize
        rate.record(progress.completedBytes)
        archiveRate.record(progress.archiveBytesRead)
        bytesPerSecond = rate.bytesPerSecond
        secondsRemaining =
            totalBytes > 0
            ? rate.secondsRemaining(completed: completedBytes, total: totalBytes)
            : archiveRate.secondsRemaining(completed: archiveBytesRead, total: archiveSize)
    }

    /// A retry — after a wrong password, say — starts the measurement over.
    func restartMeasurement() {
        rate = RateEstimate()
        archiveRate = RateEstimate()
        bytesPerSecond = nil
        secondsRemaining = nil
        completedBytes = 0
        archiveBytesRead = 0
    }

    func finish(_ outcome: ArchiveOutcome, at url: URL) {
        assert(state == .running || state == .paused, "Job.finish from \(state); only a started job ends")
        self.outcome = outcome
        resultURL = url
        completedBytes = max(completedBytes, totalBytes)
        secondsRemaining = nil
        currentPath = ""
        note = nil
        state = .finished
    }

    func fail(_ error: any Error) {
        assert(state == .running || state == .paused, "Job.fail from \(state); only a started job fails")
        if error is CancellationError || error.sevenZipCode == .cancelled {
            state = .cancelled
        } else {
            failure = error
            state = .failed
        }
        secondsRemaining = nil
        currentPath = ""
        note = nil
    }

    func attach(_ task: Task<Void, Never>) {
        assert(self.task == nil, "Job.attach called twice; cancel() would miss the first task")
        self.task = task
    }

    func pause() {
        guard isExtraction, state == .running else { return }
        state = .paused
        bytesPerSecond = nil
        secondsRemaining = nil
        rate.suspend()
        archiveRate.suspend()
        pauseGate.pause()
    }

    func resume() {
        guard state == .paused else { return }
        state = .running
        pauseGate.resume()
    }

    func togglePause() {
        if isPaused { resume() } else { pause() }
    }

    func cancel() {
        switch state {
        case .waiting:
            state = .cancelled
        case .running, .paused:
            pauseGate.cancel()
            task?.cancel()
        default:
            break
        }
    }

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
            if let testReport { return testReport.summary }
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
            return failure?.archiveDescription ?? String(localized: "Failed")
        case .cancelled:
            return String(localized: "Cancelled")
        }
    }
}

nonisolated extension Error {
    /// The engine's own reason where there is one, the system's otherwise.
    ///
    /// Sentence case, not title case: `localizedCapitalized` would turn
    /// "the password is not correct" into a headline.
    var archiveDescription: String {
        guard let code = sevenZipCode else { return localizedDescription }
        let reason = String(describing: code)
        return reason.prefix(1).localizedUppercase + reason.dropFirst()
    }
}

#if DEBUG
    extension Job {
        /// Previews have no transfer to measure a rate from.
        func seedSecondsRemainingForPreview(_ seconds: TimeInterval) {
            secondsRemaining = seconds
        }
    }
#endif
