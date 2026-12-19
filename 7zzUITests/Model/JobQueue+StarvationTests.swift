//
//  JobQueue+StarvationTests.swift
//  7zzUITests
//
//  Deterministic bounded aging keeps lower-priority waiting jobs from being
//  starved by a continuous stream of higher-priority arrivals.
//

import XCTest

@testable import _7zzUI

@MainActor
final class JobQueueStarvationTests: JobQueueSchedulingTestCase {
    func testLowestJobEventuallyStartsUnderContinuousHighestStream() async throws {
        preferences.maxConcurrentOperations = 1
        preferences.maxConcurrentExtractions = 4
        preferences.maxConcurrentCompressions = 4

        let blocker = try XCTUnwrap(queue.enqueue([extract("blocker")]).first)
        try await waitForStarts(1)

        let low = try XCTUnwrap(queue.enqueue([extract("low")]).first)
        low.effectivePriority = .lowest
        _ = enqueueHighest(0)
        var nextHighIndex = 1

        gate.finish(blocker)
        try await finish(blocker)

        // Only the blocker has started so far; each iteration consumes the
        // next start, including any highest job that started while the
        // blocker was finishing.
        var startedCount = 1
        var lowStarted = false
        // Aging promotes one step per 4 starts up to highest; 17 starts is
        // enough for lowest to reach highest and win the FIFO tie against
        // later arrivals. Allow a margin so the test fails on starvation.
        for _ in 0..<30 {
            let expectedCount = startedCount + 1
            try await waitUntil { self.gate.started.count >= expectedCount }
            startedCount = gate.started.count
            let latest = try XCTUnwrap(gate.started.last)
            if latest.id == low.id {
                lowStarted = true
                break
            }
            XCTAssertEqual(low.state, .waiting)
            XCTAssertEqual(low.effectivePriority, .lowest, "aging must not change effectivePriority")
            gate.finish(latest)
            // Replace the finishing high job before yielding so the stream
            // never has a gap in which the low job could start merely because
            // the queue was briefly empty.
            _ = enqueueHighest(nextHighIndex)
            nextHighIndex += 1
            try await finish(latest)
        }

        XCTAssertTrue(lowStarted, "lowest-priority job was starved by the highest stream")
        XCTAssertEqual(gate.started.last?.id, low.id)
        gate.finish(low)
        try await finish(low)
        XCTAssertTrue(queue.reservedDestinationPaths.isEmpty)
    }

    private func enqueueHighest(_ index: Int) -> Job? {
        let job = queue.enqueue([testArchive("high-\(index)")]).first
        job?.effectivePriority = .highest
        return job
    }
}
