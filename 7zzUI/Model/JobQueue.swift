//
//  JobQueue.swift
//  7zzUI
//
//  The queue, and the logic that actually runs a job.
//
//  Defaults keep the original one-at-a-time model. Preferences can raise the
//  overall, extraction and compression limits; the scheduler in
//  JobQueue+Scheduling.swift fills those slots from the waiting jobs in
//  priority order.
//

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
    /// Copies out of an archive that another app changed and that are about to
    /// be deleted: offers to save them somewhere.
    func offerToKeep(_ files: [URL], archiveName: String) async
}

extension JobInteraction {
    func offerToKeep(_ files: [URL], archiveName: String) async {}
}

@MainActor @Observable
final class JobQueue {
    private(set) var jobs: [Job] = []
    weak var interaction: (any JobInteraction)?
    @ObservationIgnored var onEnqueue: (([Job]) -> Void)?
    @ObservationIgnored var onIdle: (() -> Void)?
    /// Opens the destination folder for the conditional action; tests replace
    /// this so they do not launch Finder windows.
    @ObservationIgnored var openDestination: (URL) -> Void = { SystemWorkspaceClient.shared.open($0) }
    /// Moves an extracted archive to the Trash; tests replace this so they do
    /// not fill the real one. Called off the main actor.
    @ObservationIgnored var trashItem: @Sendable (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }
    /// Security-scoped starts/stops; tests replace this to count them.
    @ObservationIgnored var securityScope = SecurityScope.live
    /// Canonical archive paths whose source is being trashed right now.
    /// Main-actor owned, so two jobs finishing together move it only once.
    @ObservationIgnored var trashingArchives: Set<String> = []
    /// Called when a compression or extraction actually starts running, so
    /// the app can come to the front. Tests replace it.
    @ObservationIgnored var activateForTaskStart: ((Job) -> Void)?

    let preferences: Preferences
    let powerSourceMonitor: PowerSourceMonitor

    @ObservationIgnored var nextEnqueueOrder = 0
    @ObservationIgnored var pumping = false
    @ObservationIgnored var needsPump = false
    @ObservationIgnored var suppressPump = false
    @ObservationIgnored var wasBusy = false
    /// Which lane the separate-extraction scheduler prefers next. Toggled
    /// after every start so both lanes make progress.
    @ObservationIgnored var separateLanePrefersExtraction = true
    /// Canonical paths already chosen as destinations by jobs that have not
    /// created their output yet. Main-actor owned; released when the job ends.
    @ObservationIgnored var reservedDestinationPaths: Set<String> = []
    /// Number of jobs the scheduler has started; drives deterministic aging.
    @ObservationIgnored var schedulerStartCount = 0

    #if DEBUG
        /// Deterministic scheduling tests replace the engine operation so
        /// they can hold jobs without building large fixtures.
        @ObservationIgnored var testOperationRunner: (@MainActor (Job) async throws -> (ArchiveOutcome, URL))?
        /// Records the thread limit read by the real operation call sites.
        @ObservationIgnored var testObservedThreadLimits: [Int?] = []
        /// Lets tests observe a running job's QoS when the effective priority
        /// changes (preferences or power source).
        @ObservationIgnored var testQoSChangeObserver: ((Job) -> Void)?
    #endif

    init(preferences: Preferences, monitor: PowerSourceMonitor? = nil) {
        self.preferences = preferences
        let monitor = monitor ?? PowerSourceMonitor()
        self.powerSourceMonitor = monitor
        monitor.onChange = { [weak self] in
            self?.powerSourceDidChange()
        }
        monitor.start()
        observePreferences()
        applyEffectivePriorities()
    }

    // MARK: - Queue

    var runningJobs: [Job] { jobs.filter(\.isActive) }
    var runningJob: Job? { runningJobs.first }
    var waitingCount: Int { jobs.count(where: { $0.state == .waiting }) }
    var hasFinishedJobs: Bool { jobs.contains(where: \.isFinished) }
    var isBusy: Bool { jobs.contains(where: { !$0.isFinished }) }

    @discardableResult
    func enqueue(_ requests: [JobRequest]) -> [Job] {
        let new = requests.map(Job.init)
        for job in new { register(job) }
        jobs.append(contentsOf: new)
        if !new.isEmpty { wasBusy = true }
        onEnqueue?(new)
        pumpIfNeeded()
        return new
    }

    /// Takes finished jobs off the list and stops the others.
    func remove(_ job: Job) {
        if job.isFinished { jobs.removeAll { $0 === job } } else { job.cancel() }
    }

    func clearFinished() {
        jobs.removeAll(where: \.isFinished)
    }

    func cancelAll() {
        suppressPump = true
        for job in jobs where !job.isFinished { job.cancel() }
        suppressPump = false
        pumpIfNeeded()
    }

    /// Cancels everything and returns once it has stopped, or after `limit`
    /// for an engine call that does not come back.
    func cancelAllAndWait(limit: Duration = .seconds(5)) async {
        cancelAll()
        let deadline = ContinuousClock.now + limit
        while isBusy, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: - Running

    func start(_ job: Job) {
        assert(job.state == .waiting, "JobQueue starts only waiting jobs")
        schedulerStartCount += 1
        let priority = preferences.effectivePriority(isOnBattery: powerSourceMonitor.isOnBattery)
        job.effectivePriority = priority
        job.operationQoS.update(priority.qualityOfService)
        job.begin()
        wasBusy = true
        if preferences.bringToFrontOnTaskStart && (job.isCompression || job.isExtraction) {
            activateForTaskStart?(job)
        }
        // Unstructured on purpose: this is the handle `job.cancel()` pulls,
        // and it must not inherit cancellation from any pump.
        let task = Task(priority: priority.taskPriority) { @MainActor in
            do {
                let (outcome, url) = try await self.runOperation(job)
                job.finish(outcome, at: url)
                self.revealIfNeeded(job)
            } catch {
                job.fail(error)
            }
            self.operationDidEnd(job)
        }
        job.attach(task)
    }

    // MARK: - Destination reservations

    nonisolated static func destinationKey(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
    }

    func isDestinationReserved(_ url: URL) -> Bool {
        reservedDestinationPaths.contains(Self.destinationKey(url))
    }

    /// Reserves paths for a destination selected before an await, so another
    /// concurrent job steps aside to a unique name even before the first
    /// engine operation creates anything on disk.
    @discardableResult
    func reserveDestinations(_ urls: [URL]) -> [String] {
        let keys = urls.map(Self.destinationKey)
        reservedDestinationPaths.formUnion(keys)
        return keys
    }

    func releaseDestinations(_ keys: [String]) {
        reservedDestinationPaths.subtract(keys)
    }

    func reserveExtractionTarget(
        _ target: ArchiveNaming.ExtractionTarget, base: URL
    ) -> [String] {
        let baseKey = Self.destinationKey(base)
        let destinationKey = Self.destinationKey(target.destination)
        if destinationKey == baseKey {
            let resultKey = Self.destinationKey(target.result)
            // A selection that extracts straight into an existing folder shares
            // that folder by design; only reserve the item it writes beside.
            return resultKey == baseKey ? [] : reserveDestinations([target.result])
        }
        return reserveDestinations([target.destination, target.result])
    }

    private func runOperation(_ job: Job) async throws -> (ArchiveOutcome, URL) {
        #if DEBUG
            if let testOperationRunner {
                return try await testOperationRunner(job)
            }
        #endif
        return try await perform(job)
    }

    private func revealIfNeeded(_ job: Job) {
        guard job.shouldRevealWhenDone else { return }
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
                SystemWorkspaceClient.shared.open(result)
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
