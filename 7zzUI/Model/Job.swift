//
//  Job.swift
//  7zzUI
//
//  One queued operation and its live state.
//

import AppKit
import Foundation
import Observation
import SevenZipCore
import SevenZipKit

nonisolated struct CompressionRequest: Sendable {
    var sources: [URL]
    var output: URL
    var formatName: String
    var profile: CompressionProfile
    var password: String?
    /// What a zip's password encrypts with; other formats have no choice.
    var zipEncryption: ZipEncryption = .aes256
    /// Save `password` to the Keychain once the archive is built.
    var remembersPassword = false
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
    /// The live archive while the job is queued or running; released when the
    /// job ends so finished jobs do not keep its COM handler and file open.
    var archive: Archive?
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
    /// The folder the browser's own file is in, also for an archive nested
    /// inside it: what "different from the archive's folder" compares with.
    var archiveFolder: URL? = nil
    /// The root archive's quarantine properties, read while its security
    /// scope was open, for the extracted files to inherit.
    var archiveQuarantine: Quarantine.Properties? = nil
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
    @ObservationIgnored private(set) var request: JobRequest
    /// The archive being read, or the archive being written.
    let title: String
    let pauseGate = PauseGate()

    // Not private(set): the transitions in Job+Transitions.swift mutate
    // state, the rates and task from another file, where private cannot reach.
    var state: State = .waiting
    /// The priority the scheduler currently uses for this job, after the
    /// configured priority and the battery override are applied.
    var effectivePriority: JobPriority = .normal
    /// The live QoS handed to engine work for this job. Updating it changes
    /// running work at its next progress checkpoint.
    @ObservationIgnored let operationQoS = OperationQoS()
    /// Monotonic enqueue sequence, used to keep FIFO order for equal priorities.
    var enqueueOrder = 0
    /// Scheduler start count when this job was enqueued. The scheduler uses
    /// the start count since then for deterministic anti-starvation aging;
    /// `effectivePriority` stays what the person/QoS sees.
    @ObservationIgnored var schedulingStartBaseline = 0
    /// Lets the queue re-evaluate when a job is paused, resumed or cancelled.
    @ObservationIgnored var onStateChange: (() -> Void)?
    var totalBytes: UInt64 = 0
    var completedBytes: UInt64 = 0
    /// How far through the archive file the engine has read, and its size.
    /// gzip never says how big it unpacks to, so for a `.tar.gz` these drive
    /// the bar and the time left instead.
    var archiveBytesRead: UInt64 = 0
    var archiveSize: UInt64 = 0
    var currentPath = ""
    var bytesPerSecond: Double?
    var secondsRemaining: TimeInterval?

    /// The folder an extraction writes into, once the queue has settled it —
    /// the progress window names it the way the Finder names a copy's target.
    var destinationFolder: URL?
    /// Set when the job ends: the folder written to, or the archive created.
    var resultURL: URL?
    var outcome: ArchiveOutcome?
    var failure: (any Error)?
    /// Filled in while waiting, e.g. "Asking for a password".
    var note: String?
    /// A question to the person is open.
    @ObservationIgnored var isWaitingForAnswer = false
    /// Answered, but another job took its place meanwhile.
    @ObservationIgnored var isWaitingForSlot = false

    var rate = RateEstimate()
    var archiveRate = RateEstimate()
    var task: Task<Void, Never>?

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

    var isCompression: Bool {
        if case .compress = request { return true }
        return false
    }

    /// Set when a test finishes, healthy or not. The queue takes older ones
    /// back: a report has a row for every entry.
    var testReport: TestReport? {
        didSet {
            if let testReport { testVerdict = (testReport.summary, testReport.isHealthy) }
        }
    }
    /// What the job's row says of its report, also once that is gone.
    private(set) var testVerdict: (summary: String, isHealthy: Bool)?

    /// Whether opening the job's row would do anything: a running one has
    /// nothing to show yet.
    var canOpen: Bool { testReport != nil || resultURL != nil || browsableArchive != nil }

    /// Drops what only running the job needed, passwords and the live browser
    /// archive above all, keeping what its row still says and does.
    func releasePayload() {
        switch request {
        case .extractEntries(var selection):
            selection.archive = nil
            selection.password = nil
            selection.archiveQuarantine = nil
            // Still not `nil`, which would mean the whole archive.
            if selection.indexes != nil { selection.indexes = [] }
            request = .extractEntries(selection)
        case .compress(var compression):
            compression.sources = []
            compression.password = nil
            request = .compress(compression)
        case .extract, .test:
            break
        }
    }

    /// The archive file a browser can open for this job, if there is one.
    var browsableArchive: URL? {
        switch request {
        case .extract(let archive, _, _), .test(let archive): archive
        default: nil
        }
    }

    /// Whether finishing this job should apply the "After extracting" choice.
    /// Tests produce no result; every other job does, including Finder
    /// extractions that land beside the archive.
    var shouldRevealWhenDone: Bool { !isTest }

    /// Whether the destination is a different folder from the source archive's.
    /// Compression has no source archive to share a folder with, so its output
    /// destination counts as different.
    var destinationIsDifferentFromArchive: Bool {
        guard let destinationFolder, let archiveFolder else { return true }
        return destinationFolder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            != archiveFolder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
    }

    /// The folder holding the source archive, for jobs that read one.
    private var archiveFolder: URL? {
        switch request {
        case .extract(let archive, _, _):
            archive.deletingLastPathComponent()
        case .extractEntries(let selection):
            selection.archiveFolder ?? selection.keychainURL?.deletingLastPathComponent()
        case .compress, .test:
            nil
        }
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
    /// Running or paused: started, and not over yet.
    var isActive: Bool { state == .running || state == .paused }
    /// Counts towards the limit on simultaneous jobs. One that is paused, or
    /// waits for a password, does no work and lets others go ahead.
    var occupiesSlot: Bool { state == .running && !isWaitingForAnswer && !isWaitingForSlot }
    var canPause: Bool { (isExtraction || isCompression) && isActive }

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
