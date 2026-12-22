//
//  DockProgressTests.swift
//  7zzUITests
//
//  Pure Dock progress aggregation, badge counts and per-job finish tracking.
//

import XCTest

@testable import _7zzUI

@MainActor
final class DockProgressTests: XCTestCase {
    func testSingleJobKeepsItsProgressAndCountsWaitingJobsInBadge() throws {
        let job = DockProgressJob(
            phase: .running, fraction: 0.42, totalBytes: 1000, completedBytes: 420)

        let metrics = DockProgressMetrics(jobs: [job], waitingCount: 2)

        XCTAssertEqual(metrics.activeCount, 1)
        XCTAssertEqual(metrics.waitingCount, 2)
        XCTAssertEqual(try XCTUnwrap(metrics.fraction), 0.42, accuracy: 0.0001)
        XCTAssertFalse(metrics.isIndeterminate)
        XCTAssertEqual(metrics.badgeLabel, "3")
    }

    func testMultipleJobsWeightProgressByTotalBytes() throws {
        let small = DockProgressJob(
            phase: .running, fraction: 0.9, totalBytes: 200, completedBytes: 180)
        let large = DockProgressJob(
            phase: .running, fraction: 0.1, totalBytes: 1000, completedBytes: 100)

        let metrics = DockProgressMetrics(jobs: [small, large], waitingCount: 1)

        XCTAssertEqual(metrics.activeCount, 2)
        XCTAssertEqual(try XCTUnwrap(metrics.fraction), 280.0 / 1200.0, accuracy: 0.0001)
        XCTAssertFalse(metrics.isIndeterminate)
        XCTAssertEqual(metrics.badgeLabel, "3")
    }

    func testJobsWithoutByteTotalsFallBackToAverageFraction() throws {
        let first = DockProgressJob(phase: .running, fraction: 0.25)
        let second = DockProgressJob(phase: .paused, fraction: 0.75)

        let metrics = DockProgressMetrics(jobs: [first, second], waitingCount: 0)

        XCTAssertEqual(metrics.activeCount, 2)
        XCTAssertEqual(try XCTUnwrap(metrics.fraction), 0.5, accuracy: 0.0001)
        XCTAssertFalse(metrics.isIndeterminate)
        XCTAssertEqual(metrics.badgeLabel, "2")
    }

    func testAnyIndeterminateActiveJobMakesTheDockBarIndeterminate() {
        let determinate = DockProgressJob(
            phase: .running, fraction: 0.5, totalBytes: 100, completedBytes: 50)
        let unknown = DockProgressJob(phase: .paused, fraction: nil)

        let metrics = DockProgressMetrics(jobs: [determinate, unknown], waitingCount: 2)

        XCTAssertEqual(metrics.activeCount, 2)
        XCTAssertNil(metrics.fraction)
        XCTAssertTrue(metrics.isIndeterminate)
        XCTAssertEqual(metrics.badgeLabel, "4")
    }

    func testNoActiveJobsClearsProgressAndBadge() {
        let waiting = DockProgressJob(phase: .waiting)
        let finished = DockProgressJob(phase: .finished, fraction: 1)

        let metrics = DockProgressMetrics(jobs: [waiting, finished], waitingCount: 1)

        XCTAssertEqual(metrics.activeCount, 0)
        XCTAssertNil(metrics.fraction)
        XCTAssertFalse(metrics.isIndeterminate)
        XCTAssertNil(metrics.badgeLabel)
    }

    func testFinishTrackerReportsEachActiveJobEndingFinishedOrFailedOnce() {
        let first = UUID()
        let second = UUID()
        let third = UUID()
        var tracker = DockProgressFinishTracker()

        let started = tracker.update(with: [
            DockProgressJob(id: first, phase: .running),
            DockProgressJob(id: second, phase: .paused),
            DockProgressJob(id: third, phase: .waiting),
        ])
        XCTAssertTrue(started.isEmpty)
        XCTAssertFalse(tracker.isEmpty)

        let firstEnded = tracker.update(with: [
            DockProgressJob(id: first, phase: .finished),
            DockProgressJob(id: second, phase: .running),
            DockProgressJob(id: third, phase: .running),
        ])
        XCTAssertEqual(firstEnded, [first], "a finished job is reported once")

        let secondEnded = tracker.update(with: [
            DockProgressJob(id: first, phase: .finished),
            DockProgressJob(id: second, phase: .failed),
            DockProgressJob(id: third, phase: .running),
        ])
        XCTAssertEqual(secondEnded, [second], "a failed job is reported once")

        let thirdEnded = tracker.update(with: [
            DockProgressJob(id: first, phase: .finished),
            DockProgressJob(id: second, phase: .failed),
            DockProgressJob(id: third, phase: .cancelled),
        ])
        XCTAssertTrue(thirdEnded.isEmpty, "a cancellation asks for no attention")
        XCTAssertTrue(tracker.isEmpty, "tracking clears when no jobs are active")
    }

    func testFinishTrackerIgnoresJobsThatWereNeverActive() {
        let waiting = UUID()
        let failed = UUID()
        var tracker = DockProgressFinishTracker()

        XCTAssertTrue(
            tracker.update(with: [
                DockProgressJob(id: waiting, phase: .waiting),
                DockProgressJob(id: failed, phase: .failed),
            ]).isEmpty)

        XCTAssertTrue(
            tracker.update(with: [
                DockProgressJob(id: waiting, phase: .failed),
                DockProgressJob(id: failed, phase: .failed),
            ]).isEmpty)
    }

    func testFinishTrackerReportsMultipleEndingsAndRearmsAfterIdle() {
        let first = UUID()
        let second = UUID()
        var tracker = DockProgressFinishTracker()

        _ = tracker.update(with: [
            DockProgressJob(id: first, phase: .running),
            DockProgressJob(id: second, phase: .running),
        ])
        let ended = tracker.update(with: [
            DockProgressJob(id: first, phase: .finished),
            DockProgressJob(id: second, phase: .failed),
        ])
        XCTAssertEqual(Set(ended), Set([first, second]))
        XCTAssertTrue(tracker.update(with: []).isEmpty)
        XCTAssertTrue(tracker.isEmpty)

        let next = UUID()
        _ = tracker.update(with: [DockProgressJob(id: next, phase: .running)])
        XCTAssertEqual(
            tracker.update(with: [DockProgressJob(id: next, phase: .finished)]),
            [next])
    }

    func testTileSnapshotQuantizesProgressToBarPixelSteps() {
        XCTAssertEqual(DockProgressTileSnapshot.quantizedStep(for: 0), 0)
        XCTAssertEqual(DockProgressTileSnapshot.quantizedStep(for: 0.5), 56)
        XCTAssertEqual(DockProgressTileSnapshot.quantizedStep(for: 1), 112)
        XCTAssertEqual(DockProgressTileSnapshot.quantizedStep(for: -1), 0)
        XCTAssertEqual(DockProgressTileSnapshot.quantizedStep(for: 2), 112)

        let first = DockProgressJob(phase: .running, fraction: 50.0 / 112.0)
        let nearlySame = DockProgressJob(phase: .running, fraction: 50.2 / 112.0)
        let nextStep = DockProgressJob(phase: .running, fraction: 51.0 / 112.0)
        let firstSnapshot = DockProgressTileSnapshot(
            metrics: DockProgressMetrics(jobs: [first], waitingCount: 0),
            isDockIconHidden: false)
        let nearlySameSnapshot = DockProgressTileSnapshot(
            metrics: DockProgressMetrics(jobs: [nearlySame], waitingCount: 0),
            isDockIconHidden: false)
        let nextStepSnapshot = DockProgressTileSnapshot(
            metrics: DockProgressMetrics(jobs: [nextStep], waitingCount: 0),
            isDockIconHidden: false)

        XCTAssertEqual(firstSnapshot.quantizedStep, 50)
        XCTAssertEqual(firstSnapshot, nearlySameSnapshot)
        XCTAssertNotEqual(firstSnapshot, nextStepSnapshot)
        XCTAssertEqual(firstSnapshot.barValue ?? -1, 50.0 / 112.0 * 100, accuracy: 0.0001)
    }

    func testTileStateSkipsUnchangedAndHiddenTicksThenClearsOnce() {
        var state = DockProgressTileState()
        let idle = DockProgressMetrics(jobs: [], waitingCount: 0)
        let active = DockProgressMetrics(
            jobs: [DockProgressJob(phase: .running, fraction: 0.25)], waitingCount: 0)

        XCTAssertNil(state.advance(for: idle, isDockIconHidden: false))
        XCTAssertNil(state.advance(for: active, isDockIconHidden: true))

        guard
            case .show(let first, let previous)? = state.advance(
                for: active, isDockIconHidden: false)
        else {
            return XCTFail("active jobs should show the tile")
        }
        XCTAssertTrue(first.visible)
        XCTAssertEqual(first.quantizedStep, 28)
        XCTAssertFalse(previous.visible)

        XCTAssertNil(state.advance(for: active, isDockIconHidden: false))

        XCTAssertEqual(state.advance(for: active, isDockIconHidden: true), .clear)
        XCTAssertNil(state.advance(for: active, isDockIconHidden: true))
        XCTAssertNil(state.advance(for: idle, isDockIconHidden: false))

        guard
            case .show(_, let restored)? = state.advance(
                for: active, isDockIconHidden: false)
        else {
            return XCTFail("unhiding the Dock should show the tile again")
        }
        XCTAssertFalse(restored.visible)
    }

    func testTileStateDedupesIndeterminateBytesAndShowsBadgeChanges() {
        var state = DockProgressTileState()
        func metrics(completed: UInt64, waiting: Int) -> DockProgressMetrics {
            DockProgressMetrics(
                jobs: [
                    DockProgressJob(
                        phase: .running, fraction: nil, totalBytes: 100,
                        completedBytes: completed)
                ],
                waitingCount: waiting)
        }

        guard
            case .show(let first, _)? = state.advance(
                for: metrics(completed: 10, waiting: 0), isDockIconHidden: false)
        else {
            return XCTFail("an indeterminate job should show the tile")
        }
        XCTAssertTrue(first.isIndeterminate)
        XCTAssertNil(first.quantizedStep)
        XCTAssertNil(first.barValue)

        XCTAssertNil(
            state.advance(for: metrics(completed: 20, waiting: 0), isDockIconHidden: false))

        guard
            case .show(let updated, let previous)? = state.advance(
                for: metrics(completed: 30, waiting: 1), isDockIconHidden: false)
        else {
            return XCTFail("a badge change should redraw the tile")
        }
        XCTAssertTrue(updated.isIndeterminate)
        XCTAssertEqual(updated.badgeLabel, "2")
        XCTAssertTrue(previous.isIndeterminate)
    }
}
