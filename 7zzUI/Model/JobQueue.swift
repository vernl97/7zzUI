//
//  JobQueue.swift
//  7zzUI
//
//  The queue, and the logic that actually runs a job.
//
//  Jobs run one at a time on purpose. Compression already saturates every
//  core the machine has, and two extractions racing for the same disk finish
//  later than the same two in sequence — a queue is the honest model, not a
//  limitation to work around.
//

import AppKit
import Foundation
import Observation
import SevenZipKit

nonisolated struct PasswordAnswer: Sendable {
    var password: String
    var remember: Bool
}

/// The parts of a job that need a human. Implemented by `AppModel`, which
/// owns the windows the questions appear in.
@MainActor
protocol JobInteraction: AnyObject {
    /// `offersKeychain` false hides "remember": there is no file to key it to.
    func askPassword(for archive: URL, incorrect: Bool, offersKeychain: Bool) async -> PasswordAnswer?
    /// Presents an open panel and records the grant. `nil` means the user
    /// backed out.
    func askWritableFolder(message: String, suggesting: URL?) async -> URL?
}

@MainActor @Observable
final class JobQueue {
    private(set) var jobs: [Job] = []
    weak var interaction: (any JobInteraction)?
    @ObservationIgnored var onEnqueue: (([Job]) -> Void)?
    @ObservationIgnored var onIdle: (() -> Void)?
    /// Opens the destination folder for the conditional action; tests replace
    /// this so they do not launch Finder windows.
    @ObservationIgnored var openDestination: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Called when a compression or extraction actually starts running, so
    /// the app can come to the front. Tests replace it.
    @ObservationIgnored var activateForTaskStart: ((Job) -> Void)?

    let preferences: Preferences
    private var pumping = false

    init(preferences: Preferences) {
        self.preferences = preferences
    }

    // MARK: - Queue

    var runningJob: Job? { jobs.first { $0.state == .running || $0.state == .paused } }
    var waitingCount: Int { jobs.count(where: { $0.state == .waiting }) }
    var hasFinishedJobs: Bool { jobs.contains(where: \.isFinished) }
    var isBusy: Bool { runningJob != nil || waitingCount > 0 }

    @discardableResult
    func enqueue(_ requests: [JobRequest]) -> [Job] {
        let new = requests.map(Job.init)
        jobs.append(contentsOf: new)
        onEnqueue?(new)
        pumpIfNeeded()
        return new
    }

    func clearFinished() {
        jobs.removeAll(where: \.isFinished)
    }

    func cancelAll() {
        for job in jobs where !job.isFinished { job.cancel() }
    }

    private func pumpIfNeeded() {
        guard !pumping else { return }
        pumping = true
        Task { @MainActor in
            while let next = jobs.first(where: { $0.state == .waiting }) {
                await run(next)
            }
            pumping = false
            if !isBusy {
                onIdle?()
            }
        }
    }

    private func run(_ job: Job) async {
        assert(
            runningJob == nil,
            "JobQueue runs one job at a time, but \(runningJob.map { "\($0.state)" } ?? "") job is still active")
        job.begin()
        if preferences.bringToFrontOnTaskStart && (job.isCompression || job.isExtraction) {
            activateForTaskStart?(job)
        }
        // Unstructured on purpose: this is the handle `job.cancel()` pulls,
        // and it must not inherit cancellation from the pump.
        let task = Task { @MainActor in
            do {
                let (outcome, url) = try await perform(job)
                job.finish(outcome, at: url)
                if job.shouldRevealWhenDone {
                    switch preferences.postExtractionAction {
                    case .nothing:
                        break
                    case .reveal:
                        job.revealResult()
                    case .open:
                        // A folder is what "open folder" means; a file is only
                        // revealed, since opening it would launch whatever app
                        // claims it.
                        if let result = job.resultURL, ArchiveNaming.isDirectory(result) {
                            NSWorkspace.shared.open(result)
                        } else {
                            job.revealResult()
                        }
                    case .openWhenDifferent:
                        if job.destinationIsDifferentFromArchive,
                            let destinationFolder = job.destinationFolder
                        {
                            openDestination(destinationFolder)
                        }
                    }
                }
            } catch {
                job.fail(error)
            }
        }
        job.attach(task)
        await task.value
    }

    private func perform(_ job: Job) async throws -> (ArchiveOutcome, URL) {
        switch job.request {
        case .extract(let archive, let placement, _):
            try await extract(archive, placement: placement, for: job)
        case .extractEntries(let selection):
            try await extract(selection, for: job)
        case .compress(let request):
            try await compress(request, for: job)
        case .test(let archive):
            try await test(archive, for: job)
        }
    }

    // Here, not in an extension file, so `jobs` can stay private(set).
    #if DEBUG
        func seedForPreview(_ jobs: [Job]) {
            self.jobs = jobs
        }
    #endif
}

nonisolated extension Error {
    var isPasswordProblem: Bool {
        sevenZipCode == .passwordRequired || sevenZipCode == .passwordWrong
    }
}
