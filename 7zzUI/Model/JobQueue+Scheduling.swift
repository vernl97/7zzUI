//
//  JobQueue+Scheduling.swift
//  7zzUI
//
//  Choosing which waiting jobs start next, within the configured limits and
//  at the effective priority.
//

import Foundation
import Observation

extension JobQueue {
    // MARK: - Registration and priority

    /// Deterministic aging: every this many scheduler starts a waiting job is
    /// passed over, its scheduling rank moves up one step, capped at highest.
    /// Scheduler-only; `effectivePriority` (shown to people and used for QoS)
    /// never changes because of aging.
    static let agingStartsPerStep = 4
    static let maximumAgingSteps = 4

    func register(_ job: Job) {
        job.enqueueOrder = nextEnqueueOrder
        nextEnqueueOrder += 1
        job.schedulingStartBaseline = schedulerStartCount
        let priority = currentEffectivePriority()
        job.effectivePriority = priority
        job.operationQoS.update(priority.qualityOfService)
        job.onStateChange = { [weak self] in
            Task { @MainActor [weak self] in
                self?.jobStateDidChange()
            }
        }
    }

    func currentEffectivePriority() -> JobPriority {
        preferences.effectivePriority(isOnBattery: powerSourceMonitor.isOnBattery)
    }

    func applyEffectivePriorities() {
        let priority = currentEffectivePriority()
        for job in jobs where !job.isFinished {
            job.effectivePriority = priority
            job.operationQoS.update(priority.qualityOfService)
            #if DEBUG
                if job.isActive {
                    testQoSChangeObserver?(job)
                }
            #endif
        }
    }

    /// The thread limit for the next engine operation. Debug builds record
    /// the value read at the operation call sites for the scheduling tests.
    func threadLimitForOperation() -> Int? {
        let limit = preferences.maxThreadsPerOperation
        #if DEBUG
            testObservedThreadLimits.append(limit)
        #endif
        return limit
    }

    // MARK: - Reacting to changes

    func observePreferences() {
        withObservationTracking {
            _ = preferences.maxConcurrentOperations
            _ = preferences.maxConcurrentExtractions
            _ = preferences.maxConcurrentCompressions
            _ = preferences.separateExtractionQueue
            _ = preferences.maxThreadsPerOperation
            _ = preferences.jobPriority
            _ = preferences.useLowestPriorityOnBattery
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.preferencesDidChange()
            }
        }
    }

    func preferencesDidChange() {
        observePreferences()
        applyEffectivePriorities()
        pumpIfNeeded()
    }

    func powerSourceDidChange() {
        applyEffectivePriorities()
        pumpIfNeeded()
    }

    func jobStateDidChange() {
        if suppressPump {
            needsPump = true
            return
        }
        pumpIfNeeded()
    }

    func operationDidEnd(_ job: Job) {
        assert(job.isFinished, "A completed operation must leave the job finished")
        pumpIfNeeded()
    }

    // MARK: - Pump

    func pumpIfNeeded() {
        if suppressPump {
            needsPump = true
            return
        }
        guard !pumping else {
            needsPump = true
            return
        }
        pumping = true
        // Starting is deferred one main-actor turn, as it always was:
        // enqueueing must not activate a window or change the job's state
        // before the caller gets its jobs back.
        Task { @MainActor [weak self] in
            self?.runPump()
        }
    }

    private func runPump() {
        repeat {
            needsPump = false
            fillSlots()
        } while needsPump
        pumping = false
        settleIdleIfNeeded()
    }

    private func fillSlots() {
        let overallCap = max(1, preferences.maxConcurrentOperations)
        while slotCount() < overallCap {
            let candidates = eligibleWaiting()
            guard let next = selectNext(from: candidates) else { break }
            start(next)
        }
    }

    private func eligibleWaiting() -> [Job] {
        let extractionCap = max(1, preferences.maxConcurrentExtractions)
        let compressionCap = max(1, preferences.maxConcurrentCompressions)
        let extractionActive = slotCount(where: { $0.isExtraction })
        let compressionActive = slotCount(where: { $0.isCompression })
        return jobs.filter { job in
            guard job.state == .waiting else { return false }
            if job.isExtraction { return extractionActive < extractionCap }
            if job.isCompression { return compressionActive < compressionCap }
            return true
        }
    }

    private func selectNext(from candidates: [Job]) -> Job? {
        guard preferences.separateExtractionQueue else { return first(of: candidates) }
        // Separate extraction queue: extractions and everything else wait in
        // independent lanes. Each lane is ordered by effective priority, but
        // lanes are served fairly instead of competing head-to-head, so a
        // high-priority extraction queue cannot starve compressions (and a
        // compression queue cannot starve extractions) within the overall cap.
        let extraction = first(of: candidates.filter(\.isExtraction))
        let general = first(of: candidates.filter { !$0.isExtraction })
        let chooseExtraction: Bool
        if extraction == nil {
            chooseExtraction = false
        } else if general == nil {
            chooseExtraction = true
        } else {
            chooseExtraction = separateLanePrefersExtraction
        }
        let chosen = chooseExtraction ? extraction : general
        if let chosen {
            separateLanePrefersExtraction = !chosen.isExtraction
        }
        return chosen
    }

    /// The one to start next: the highest priority, then the longest waiting.
    private func first(of waiting: [Job]) -> Job? {
        waiting.min { lhs, rhs in
            let left = schedulingRank(lhs)
            let right = schedulingRank(rhs)
            if left != right { return left > right }
            return lhs.enqueueOrder < rhs.enqueueOrder
        }
    }

    private func schedulingRank(_ job: Job) -> Int {
        let base = priorityRank(job.effectivePriority)
        let passedOver = max(0, schedulerStartCount - job.schedulingStartBaseline)
        let promotions = min(
            passedOver / Self.agingStartsPerStep, Self.maximumAgingSteps)
        return min(base + promotions, priorityRank(.highest))
    }

    private func priorityRank(_ priority: JobPriority) -> Int {
        switch priority {
        case .lowest: 0
        case .low: 1
        case .normal: 2
        case .high: 3
        case .highest: 4
        }
    }

    /// Jobs a new one has to fit in beside: the ones at work, and those that
    /// have been answered and are only waiting for their place back.
    private func slotCount(where predicate: (Job) -> Bool = { _ in true }) -> Int {
        jobs.count(where: { ($0.occupiesSlot || $0.isWaitingForSlot) && predicate($0) })
    }

    /// Ends a job's wait for an answer. Another job may have started in the
    /// meantime; this one then goes on when that is over, before any that has
    /// not started. (A paused job goes on at once: resuming it is an order.)
    func reclaimSlot(for job: Job) async {
        job.isWaitingForSlot = true
        job.isWaitingForAnswer = false
        defer { job.isWaitingForSlot = false }
        while !Task.isCancelled, !hasRoom(for: job) {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func hasRoom(for job: Job) -> Bool {
        let ahead = jobs.filter {
            $0.occupiesSlot || ($0.isWaitingForSlot && $0.enqueueOrder < job.enqueueOrder)
        }
        guard ahead.count < max(1, preferences.maxConcurrentOperations) else { return false }
        if job.isExtraction {
            return ahead.count(where: \.isExtraction) < max(1, preferences.maxConcurrentExtractions)
        }
        return true
    }

    private func settleIdleIfNeeded() {
        guard wasBusy, !isBusy else { return }
        wasBusy = false
        onIdle?()
    }
}
