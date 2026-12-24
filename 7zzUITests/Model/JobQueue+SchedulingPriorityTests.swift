import Foundation
import XCTest

@testable import _7zzUI

extension JobQueueSchedulingTests {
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

    // MARK: - Jobs at rest

    func testAPausedJobLetsTheNextOneStart() async throws {
        preferences.maxConcurrentOperations = 1
        let jobs = queue.enqueue([extract("first"), extract("second")])
        try await waitForStarts(1)
        XCTAssertEqual(jobs[1].state, .waiting)
        jobs[0].pause()
        try await waitForStarts(2)
        XCTAssertEqual(jobs[1].state, .running)
    }

    func testAnAnsweredJobWaitsForItsPlace() async throws {
        preferences.maxConcurrentOperations = 1
        let jobs = queue.enqueue([extract("first"), extract("second")])
        try await waitForStarts(1)
        jobs[0].isWaitingForAnswer = true
        jobs[0].onStateChange?()
        try await waitForStarts(2)

        var isBack = false
        let reclaim = Task {
            await queue.reclaimSlot(for: jobs[0])
            isBack = true
        }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(isBack, "the second job has the only place")
        jobs[1].pause()
        await reclaim.value
        XCTAssertTrue(jobs[0].occupiesSlot)
    }

    func testRemovingAFinishedJobTakesItOffTheList() async throws {
        let job = try XCTUnwrap(queue.enqueue([extract("only")]).first)
        try await waitForStarts(1)
        gate.releaseAll()
        try await finish(job)
        queue.remove(job)
        XCTAssertTrue(queue.jobs.isEmpty)
    }
}
