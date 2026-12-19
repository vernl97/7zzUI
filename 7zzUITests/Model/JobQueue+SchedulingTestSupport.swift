//
//  JobQueue+SchedulingTestSupport.swift
//  7zzUITests
//
//  Shared harness for the JobQueue scheduling tests.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
class JobQueueSchedulingTestCase: XCTestCase {
    var fixtures: Fixtures!
    var suiteName: String!
    var suite: UserDefaults!
    var preferences: Preferences!
    var battery: BatteryBox!
    var monitor: PowerSourceMonitor!
    var queue: JobQueue!
    var gate: OperationGate!

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try Fixtures()
        suiteName = "7zzUITests-\(UUID().uuidString)"
        suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        preferences = Preferences(defaults: suite)
        preferences.revealWhenDone = false
        battery = BatteryBox()
        let box = battery!
        monitor = PowerSourceMonitor(isOnBattery: { box.isOnBattery }, observesSystem: false)
        queue = JobQueue(preferences: preferences, monitor: monitor)
        gate = OperationGate()
        let gate = gate!
        queue.testOperationRunner = { job in try await gate.run(job) }
        queue.testQoSChangeObserver = { [weak gate] job in gate?.recordQoS(for: job) }
    }

    override func tearDown() async throws {
        queue?.cancelAll()
        gate?.releaseAll()
        try? await Task.sleep(for: .milliseconds(10))
        fixtures?.destroy()
        fixtures = nil
        if let suiteName {
            suite?.removePersistentDomain(forName: suiteName)
            UserDefaults.standard.removeSuite(named: suiteName)
        }
        suite = nil
        queue = nil
        monitor = nil
        battery = nil
        gate = nil
        try await super.tearDown()
    }

    func extract(_ name: String) -> JobRequest {
        .extract(archive: URL(fileURLWithPath: "/tmp/\(name).7z"))
    }

    func testArchive(_ name: String) -> JobRequest {
        .test(archive: URL(fileURLWithPath: "/tmp/\(name).7z"))
    }

    func compress(_ name: String) -> JobRequest {
        .compress(
            CompressionRequest(
                sources: [URL(fileURLWithPath: "/tmp/source")],
                output: URL(fileURLWithPath: "/tmp/\(name).7z"),
                formatName: "7z", profile: .fast, password: nil, encryptsHeader: false))
    }

    func waitForStarts(_ count: Int) async throws {
        try await waitUntil { self.gate.started.count >= count }
    }

    func waitUntil(
        timeout: TimeInterval = 5,
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("timed out waiting for condition")
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func finish(_ job: Job, timeout: TimeInterval = 5) async throws {
        try await waitUntil(timeout: timeout) { job.isFinished }
    }
}

@MainActor
final class OperationGate {
    enum Outcome: Equatable {
        case success
        case failure
        case cancelled
    }

    private(set) var started: [Job] = []
    private(set) var taskPriorities: [UUID: TaskPriority] = [:]
    /// Effective execution QoS observed from pthreads for each started job,
    /// refreshed when the scheduler re-applies priority to running work.
    private(set) var observedQoS: [UUID: QualityOfService] = [:]
    private var continuations: [UUID: CheckedContinuation<Outcome, Never>] = [:]

    var startedIDs: [UUID] { started.map(\.id) }

    func run(_ job: Job) async throws -> (ArchiveOutcome, URL) {
        started.append(job)
        taskPriorities[job.id] = Task.currentPriority
        recordQoS(for: job)
        let outcome = await withCheckedContinuation { continuation in
            continuations[job.id] = continuation
        }
        if Task.isCancelled || outcome == .cancelled {
            throw CancellationError()
        }
        if outcome == .failure {
            throw NSError(domain: "JobQueueSchedulingTests", code: 1)
        }
        let url = URL(fileURLWithPath: "/tmp/7zzui-test-\(job.id.uuidString)")
        return (ArchiveOutcome(files: 1), url)
    }

    /// Applies the job's live QoS to a thread and reads it back, restoring the
    /// caller's class so the test runner itself is unaffected.
    func recordQoS(for job: Job) {
        let previous = qos_class_self()
        job.operationQoS.applyToCurrentThread()
        observedQoS[job.id] = OperationQoS.currentThreadQualityOfService()
        _ = pthread_set_qos_class_self_np(previous, 0)
    }

    func finish(_ job: Job, with outcome: Outcome = .success) {
        continuations.removeValue(forKey: job.id)?.resume(returning: outcome)
    }

    func releaseAll() {
        let pending = continuations
        continuations = [:]
        for continuation in pending.values {
            continuation.resume(returning: .cancelled)
        }
    }
}

nonisolated final class BatteryBox: @unchecked Sendable {
    var isOnBattery = false
}
