//
//  JobQueue+SchedulingTests.swift
//  7zzUITests
//
//  Scheduling limits, priority order, battery override and the test seam that
//  holds jobs without touching the engine.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
final class JobQueueSchedulingTests: JobQueueSchedulingTestCase {
    func testDefaultsRunSequentiallyInFIFOOrder() async throws {
        XCTAssertEqual(preferences.maxConcurrentOperations, 1)
        XCTAssertEqual(preferences.maxConcurrentExtractions, 1)
        XCTAssertEqual(preferences.maxConcurrentCompressions, 1)
        XCTAssertFalse(preferences.separateExtractionQueue)
        var idleCount = 0
        queue.onIdle = { idleCount += 1 }
        let jobs = queue.enqueue([extract("1"), extract("2"), extract("3")])
        try await waitForStarts(1)
        XCTAssertEqual(queue.runningJobs.map(\.id), [jobs[0].id])
        XCTAssertEqual(queue.runningJob?.id, jobs[0].id)
        XCTAssertEqual(queue.waitingCount, 2)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(gate.startedIDs, [jobs[0].id])
        gate.finish(jobs[0])
        try await waitForStarts(2)
        XCTAssertEqual(gate.startedIDs, [jobs[0].id, jobs[1].id])
        gate.finish(jobs[1])
        try await waitForStarts(3)
        XCTAssertEqual(gate.startedIDs, [jobs[0].id, jobs[1].id, jobs[2].id])
        gate.finish(jobs[2])
        for job in jobs { try await finish(job) }
        try await waitUntil { idleCount == 1 }
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(idleCount, 1)
        XCTAssertFalse(queue.isBusy)
    }

    func testOverallCapCountsAllKinds() async throws {
        preferences.maxConcurrentOperations = 2
        preferences.maxConcurrentExtractions = 4
        preferences.maxConcurrentCompressions = 4
        let jobs = queue.enqueue([extract("a"), compress("b"), testArchive("c")])
        try await waitForStarts(2)
        XCTAssertEqual(Set(queue.runningJobs.map(\.id)), [jobs[0].id, jobs[1].id])
        XCTAssertEqual(jobs[2].state, .waiting)
        gate.finish(jobs[0])
        try await waitForStarts(3)
        XCTAssertEqual(Set(queue.runningJobs.map(\.id)), [jobs[1].id, jobs[2].id])
        for job in jobs { gate.finish(job) }
        for job in jobs { try await finish(job) }
    }

    func testExtractionCapLimitsExtractionsButNotCompression() async throws {
        preferences.maxConcurrentOperations = 5
        preferences.maxConcurrentExtractions = 2
        preferences.maxConcurrentCompressions = 5
        let jobs = queue.enqueue([extract("e1"), extract("e2"), extract("e3"), compress("c1")])
        try await waitForStarts(3)
        XCTAssertEqual(
            Set(queue.runningJobs.map(\.id)),
            [jobs[0].id, jobs[1].id, jobs[3].id])
        XCTAssertEqual(jobs[2].state, .waiting)
        gate.finish(jobs[0])
        try await waitForStarts(4)
        XCTAssertEqual(jobs[2].state, .running)
        for job in jobs { gate.finish(job) }
        for job in jobs { try await finish(job) }
    }

    func testCompressionCapLimitsCompressionsButNotTest() async throws {
        preferences.maxConcurrentOperations = 5
        preferences.maxConcurrentExtractions = 5
        preferences.maxConcurrentCompressions = 1
        let jobs = queue.enqueue([
            compress("c1"), compress("c2"), extract("e1"), testArchive("t1"),
        ])
        try await waitForStarts(3)
        XCTAssertEqual(
            Set(queue.runningJobs.map(\.id)),
            [jobs[0].id, jobs[2].id, jobs[3].id])
        XCTAssertEqual(jobs[1].state, .waiting)
        gate.finish(jobs[0])
        try await waitForStarts(4)
        XCTAssertEqual(jobs[1].state, .running)
        for job in jobs { gate.finish(job) }
        for job in jobs { try await finish(job) }
    }

    func testSeparateExtractionQueueFillsBothLanesIndependently() async throws {
        preferences.separateExtractionQueue = true
        preferences.maxConcurrentOperations = 2
        preferences.maxConcurrentExtractions = 1
        preferences.maxConcurrentCompressions = 1
        let jobs = queue.enqueue([extract("e1"), extract("e2"), compress("c1")])
        try await waitForStarts(2)
        XCTAssertEqual(Set(queue.runningJobs.map(\.id)), [jobs[0].id, jobs[2].id])
        XCTAssertEqual(jobs[1].state, .waiting)
        gate.finish(jobs[0])
        try await waitForStarts(3)
        XCTAssertEqual(jobs[1].state, .running)
        for job in jobs { gate.finish(job) }
        for job in jobs { try await finish(job) }
    }

    func testSeparateExtractionQueueServesLanesFairlyUnlikeUnifiedQueue() async throws {
        preferences.separateExtractionQueue = true
        preferences.maxConcurrentOperations = 2
        preferences.maxConcurrentExtractions = 2
        preferences.maxConcurrentCompressions = 2
        let jobs = queue.enqueue([
            extract("e1"), extract("e2"), compress("c1"),
        ])
        jobs[0].effectivePriority = .highest
        jobs[1].effectivePriority = .high
        jobs[2].effectivePriority = .normal
        try await waitForStarts(2)
        // Unified would have picked both highest extractions. Separate lanes
        // take one from each lane before giving the extraction lane a second.
        XCTAssertEqual(Set(gate.startedIDs.prefix(2)), [jobs[0].id, jobs[2].id])
        XCTAssertEqual(jobs[1].state, .waiting)
        gate.finish(jobs[0])
        try await waitForStarts(3)
        XCTAssertEqual(gate.startedIDs[2], jobs[1].id)
        for job in jobs { gate.finish(job) }
        for job in jobs { try await finish(job) }
    }

    func testUnifiedQueueUsesPriorityAcrossKinds() async throws {
        preferences.maxConcurrentOperations = 1
        preferences.maxConcurrentExtractions = 4
        preferences.maxConcurrentCompressions = 4
        try await Task.sleep(for: .milliseconds(30))
        let jobs = queue.enqueue([
            extract("blocker"), testArchive("normal"), extract("highest"), compress("low"),
        ])
        try await waitForStarts(1)
        jobs[3].effectivePriority = .low
        jobs[2].effectivePriority = .highest
        gate.finish(jobs[0])
        try await waitForStarts(2)
        XCTAssertEqual(gate.startedIDs[1], jobs[2].id)
        gate.finish(jobs[2])
        try await waitForStarts(3)
        XCTAssertEqual(gate.startedIDs[2], jobs[1].id)
        gate.finish(jobs[1])
        try await waitForStarts(4)
        XCTAssertEqual(gate.startedIDs[3], jobs[3].id)
        gate.finish(jobs[3])
        for job in jobs { try await finish(job) }
    }

    func testEqualPriorityJobsRunInFIFOOrder() async throws {
        preferences.maxConcurrentOperations = 2
        preferences.maxConcurrentExtractions = 4
        let jobs = queue.enqueue([
            extract("1"), extract("2"), extract("3"), extract("4"),
        ])
        try await waitForStarts(2)
        XCTAssertEqual(Array(gate.startedIDs.prefix(2)), [jobs[0].id, jobs[1].id])
        gate.finish(jobs[0])
        try await waitForStarts(3)
        XCTAssertEqual(gate.startedIDs[2], jobs[2].id)
        gate.finish(jobs[1])
        try await waitForStarts(4)
        XCTAssertEqual(gate.startedIDs[3], jobs[3].id)
        for job in jobs { gate.finish(job) }
        for job in jobs { try await finish(job) }
    }

    func testCancelledWaitingJobNeverStarts() async throws {
        preferences.maxConcurrentOperations = 1
        preferences.maxConcurrentExtractions = 4
        let jobs = queue.enqueue([extract("1"), extract("2"), extract("3")])
        try await waitForStarts(1)
        jobs[1].cancel()
        XCTAssertEqual(jobs[1].state, .cancelled)
        try await Task.sleep(for: .milliseconds(20))
        gate.finish(jobs[0])
        try await waitForStarts(2)
        XCTAssertEqual(gate.startedIDs, [jobs[0].id, jobs[2].id])
        gate.finish(jobs[2])
        try await finish(jobs[0])
        try await finish(jobs[2])
        XCTAssertFalse(gate.startedIDs.contains(jobs[1].id))
    }

    func testCancellingRunningJobReleasesSlot() async throws {
        let jobs = queue.enqueue([extract("1"), extract("2")])
        try await waitForStarts(1)
        jobs[0].cancel()
        gate.finish(jobs[0])
        try await waitForStarts(2)
        try await finish(jobs[0])
        XCTAssertEqual(jobs[0].state, .cancelled)
        XCTAssertEqual(jobs[1].state, .running)
        gate.finish(jobs[1])
        try await finish(jobs[1])
        XCTAssertFalse(queue.isBusy)
    }

    func testFailingJobReleasesSlot() async throws {
        let jobs = queue.enqueue([extract("1"), extract("2")])
        try await waitForStarts(1)
        gate.finish(jobs[0], with: .failure)
        try await waitForStarts(2)
        try await finish(jobs[0])
        XCTAssertEqual(jobs[0].state, .failed)
        gate.finish(jobs[1])
        try await finish(jobs[1])
        XCTAssertFalse(queue.isBusy)
    }

    func testStartedJobsUseConfiguredPriorityAndTaskPriority() async throws {
        preferences.maxConcurrentOperations = 1
        for priority in JobPriority.allCases {
            preferences.jobPriority = priority
            let job = try XCTUnwrap(queue.enqueue([extract(priority.rawValue)]).first)
            try await waitUntil { self.gate.taskPriorities[job.id] != nil }
            XCTAssertEqual(job.effectivePriority, priority)
            XCTAssertEqual(gate.taskPriorities[job.id], priority.taskPriority)
            XCTAssertEqual(job.effectivePriority.qualityOfService, priority.qualityOfService)
            XCTAssertEqual(gate.observedQoS[job.id], priority.qualityOfService)
            gate.finish(job)
            try await finish(job)
        }
    }

    func testBatteryOverrideUpdatesQueuedAndRunningJobsAndRestoresOnAC() async throws {
        preferences.jobPriority = .high
        preferences.useLowestPriorityOnBattery = true
        preferences.maxConcurrentOperations = 1
        preferences.maxConcurrentExtractions = 4
        let jobs = queue.enqueue([extract("running"), extract("queued")])
        try await waitForStarts(1)
        XCTAssertEqual(jobs[0].effectivePriority, .high)
        XCTAssertEqual(jobs[1].effectivePriority, .high)
        battery.isOnBattery = true
        monitor.refresh()
        XCTAssertEqual(jobs[0].state, .running)
        XCTAssertEqual(jobs[0].effectivePriority, .lowest)
        XCTAssertEqual(jobs[0].operationQoS.qualityOfService, .background)
        XCTAssertEqual(gate.observedQoS[jobs[0].id], .background)
        XCTAssertEqual(jobs[1].effectivePriority, .lowest)
        let onBatteryJob = try XCTUnwrap(queue.enqueue([extract("on-battery")]).first)
        XCTAssertEqual(onBatteryJob.effectivePriority, .lowest)
        XCTAssertEqual(gate.startedIDs, [jobs[0].id])
        battery.isOnBattery = false
        monitor.refresh()
        for job in jobs + [onBatteryJob] {
            XCTAssertEqual(job.effectivePriority, .high)
        }
        XCTAssertEqual(jobs[0].operationQoS.qualityOfService, .userInitiated)
        XCTAssertEqual(gate.observedQoS[jobs[0].id], .userInitiated)
        XCTAssertEqual(gate.startedIDs, [jobs[0].id])
        gate.finish(jobs[0])
        try await waitForStarts(2)
        gate.finish(jobs[1])
        try await waitForStarts(3)
        gate.finish(onBatteryJob)
        for job in jobs + [onBatteryJob] { try await finish(job) }
        XCTAssertFalse(queue.isBusy)
    }

    func testRaisingConcurrencyLimitStartsWaitingJob() async throws {
        preferences.maxConcurrentOperations = 1
        let jobs = queue.enqueue([extract("1"), testArchive("2")])
        try await waitForStarts(1)
        XCTAssertEqual(jobs[1].state, .waiting)
        preferences.maxConcurrentOperations = 2
        try await waitForStarts(2)
        XCTAssertEqual(jobs[1].state, .running)
        gate.finish(jobs[0])
        gate.finish(jobs[1])
        for job in jobs { try await finish(job) }
    }

    func testThreadLimitIsPassedToExtractAndCreate() async throws {
        let requested = min(2, Preferences.maxThreadsPerOperationLimit)
        preferences.maxThreadsPerOperation = requested
        let expected = preferences.maxThreadsPerOperation
        queue.testOperationRunner = nil
        let archive = fixtures.path("thread-source.7z")
        try await Archive.create(at: archive, from: [fixtures.tree], level: .store)
        let extractJob = try XCTUnwrap(queue.enqueue([.extract(archive: archive)]).first)
        try await finish(extractJob, timeout: 60)
        XCTAssertEqual(extractJob.state, .finished, extractJob.statusLine)
        let output = fixtures.path("out/threaded.7z")
        try FileManager.default.createDirectory(
            at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let request = CompressionRequest(
            sources: [fixtures.tree], output: output, formatName: "7z",
            profile: .fast, password: nil, encryptsHeader: false)
        let compressJob = try XCTUnwrap(queue.enqueue([.compress(request)]).first)
        try await finish(compressJob, timeout: 60)
        XCTAssertEqual(compressJob.state, .finished, compressJob.statusLine)
        XCTAssertEqual(queue.testObservedThreadLimits.count, 2)
        for observed in queue.testObservedThreadLimits {
            XCTAssertEqual(observed, expected)
        }
    }
}
