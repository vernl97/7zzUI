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
    /// The jobs still to finish, in the order they came: what the scheduler
    /// and the Dock go through on every change, however long the list of
    /// finished ones has grown. One that has just ended may still be here,
    /// until the next pump.
    private(set) var unfinishedJobs: [Job] = []
    private var jobsByID: [Job.ID: Job] = [:]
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
    /// Counts reservations made, so a destination worked out off the main
    /// actor can tell whether another job has reserved one meanwhile.
    @ObservationIgnored var reservationCount = 0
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

    /// How many finished jobs the list keeps, and how many report rows, an
    /// archive's entries each being one, the tests among them keep together.
    static let finishedJobLimit = 200
    static let testReportRowLimit = 200_000

    var runningJobs: [Job] { unfinishedJobs.filter(\.isActive) }
    var runningJob: Job? { runningJobs.first }
    var waitingCount: Int { unfinishedJobs.count(where: { $0.state == .waiting }) }
    var hasFinishedJobs: Bool { jobs.contains(where: \.isFinished) }
    var isBusy: Bool { unfinishedJobs.contains(where: { !$0.isFinished }) }

    func job(withID id: Job.ID) -> Job? { jobsByID[id] }

    @discardableResult
    func enqueue(_ requests: [JobRequest]) -> [Job] {
        let new = requests.map(Job.init)
        for job in new { register(job) }
        // Between batches only: the progress window counts a batch's finished
        // jobs until the last one ends.
        if !isBusy, jobs.count > Self.finishedJobLimit {
            setJobs(Array(jobs.suffix(Self.finishedJobLimit)))
        }
        jobs.append(contentsOf: new)
        unfinishedJobs.append(contentsOf: new)
        jobsByID.merge(new.map { ($0.id, $0) }) { _, new in new }
        if !new.isEmpty { wasBusy = true }
        onEnqueue?(new)
        pumpIfNeeded()
        return new
    }

    /// Takes finished jobs off the list and stops the others.
    func remove(_ job: Job) {
        if job.isFinished { setJobs(jobs.filter { $0 !== job }) } else { job.cancel() }
    }

    func clearFinished() {
        setJobs(jobs.filter { !$0.isFinished })
    }

    private func setJobs(_ jobs: [Job]) {
        self.jobs = jobs
        unfinishedJobs = jobs.filter { !$0.isFinished }
        jobsByID = Dictionary(jobs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func dropFinishedFromUnfinished() {
        guard unfinishedJobs.contains(where: \.isFinished) else { return }
        unfinishedJobs.removeAll(where: \.isFinished)
    }

    /// The newest reports stay, up to `limit` rows in all; an older test keeps
    /// what its row says, and opens its archive instead.
    func trimTestReports(limit: Int = testReportRowLimit) {
        var rows = 0
        var isNewest = true
        for job in jobs.reversed() {
            guard let report = job.testReport else { continue }
            rows += report.rows.count
            if rows > limit, !isNewest { job.testReport = nil }
            isNewest = false
        }
    }

    func cancelAll() {
        suppressPump = true
        for job in unfinishedJobs where !job.isFinished { job.cancel() }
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
                // Asked before the job counts as over: the app may quit then.
                let opensFolder = await self.opensResult(of: job, at: url)
                job.finish(outcome, at: url)
                self.revealIfNeeded(job, opensFolder: opensFolder)
            } catch {
                job.fail(error)
            }
            self.operationDidEnd(job)
        }
        job.attach(task)
    }

    private func runOperation(_ job: Job) async throws -> (ArchiveOutcome, URL) {
        #if DEBUG
            if let testOperationRunner {
                return try await testOperationRunner(job)
            }
        #endif
        return try await perform(job)
    }

    /// A folder is what "open folder" means; a file is only revealed, since
    /// opening it would launch whatever app claims it.
    private func opensResult(of job: Job, at url: URL) async -> Bool {
        guard job.shouldRevealWhenDone, preferences.postExtractionAction == .open else { return false }
        return await Task.detached(priority: .userInitiated) { ArchiveNaming.isDirectory(url) }.value
    }

    private func revealIfNeeded(_ job: Job, opensFolder: Bool) {
        guard job.shouldRevealWhenDone else { return }
        switch preferences.postExtractionAction {
        case .nothing:
            break
        case .reveal:
            job.revealResult()
        case .open:
            if opensFolder, let result = job.resultURL {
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
            setJobs(jobs)
        }
    #endif
}

nonisolated extension Error {
    var isPasswordProblem: Bool {
        sevenZipCode == .passwordRequired || sevenZipCode == .passwordWrong
    }
}
