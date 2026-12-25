//
//  Job+Transitions.swift
//  7zzUI
//
//  How a job moves between states.
//

import Foundation
import SevenZipCore
import SevenZipKit

extension Job {
    // MARK: - Transitions, all driven by JobQueue

    // Invariants: debug-only asserts, so tests and Debug builds stop at an
    // illegal transition instead of drawing a row in a state it can't be in.

    func begin() {
        assert(state == .waiting, "Job.begin from \(state); only a waiting job starts")
        state = .running
        note = nil
        rate = RateEstimate()
        archiveRate = RateEstimate()
    }

    func record(_ progress: ArchiveProgress) {
        // Updates travel as separate main-actor tasks, so one can land after
        // finish() or fail() and would put a stale file name or "time
        // remaining" back on a row that is done.
        guard state == .running else { return }
        if totalBytes != progress.totalBytes { totalBytes = progress.totalBytes }
        if completedBytes != progress.completedBytes { completedBytes = progress.completedBytes }
        if currentPath != progress.currentPath { currentPath = progress.currentPath }
        if archiveBytesRead != progress.archiveBytesRead { archiveBytesRead = progress.archiveBytesRead }
        if archiveSize != progress.archiveSize { archiveSize = progress.archiveSize }
        rate.record(progress.completedBytes)
        archiveRate.record(progress.archiveBytesRead)
        if bytesPerSecond != rate.bytesPerSecond { bytesPerSecond = rate.bytesPerSecond }
        let remaining =
            progress.totalBytes > 0
            ? rate.secondsRemaining(completed: progress.completedBytes, total: progress.totalBytes)
            : archiveRate.secondsRemaining(
                completed: progress.archiveBytesRead, total: progress.archiveSize)
        if secondsRemaining != remaining { secondsRemaining = remaining }
    }

    /// A retry — after a wrong password, say — starts the measurement over.
    func restartMeasurement() {
        rate = RateEstimate()
        archiveRate = RateEstimate()
        bytesPerSecond = nil
        secondsRemaining = nil
        completedBytes = 0
        archiveBytesRead = 0
    }

    func finish(_ outcome: ArchiveOutcome, at url: URL) {
        assert(state == .running || state == .paused, "Job.finish from \(state); only a started job ends")
        self.outcome = outcome
        resultURL = url
        completedBytes = max(completedBytes, totalBytes)
        secondsRemaining = nil
        currentPath = ""
        note = nil
        state = .finished
        task = nil
        releasePayload()
    }

    func fail(_ error: any Error) {
        assert(state == .running || state == .paused, "Job.fail from \(state); only a started job fails")
        if error is CancellationError || error.sevenZipCode == .cancelled {
            state = .cancelled
        } else {
            failure = error
            outcome = error.partialOutcome
            state = .failed
        }
        secondsRemaining = nil
        currentPath = ""
        note = nil
        task = nil
        releasePayload()
    }

    func attach(_ task: Task<Void, Never>) {
        assert(self.task == nil, "Job.attach called twice; cancel() would miss the first task")
        self.task = task
    }

    func pause() {
        guard isExtraction || isCompression, state == .running else { return }
        state = .paused
        bytesPerSecond = nil
        secondsRemaining = nil
        rate.suspend()
        archiveRate.suspend()
        pauseGate.pause()
        onStateChange?()
    }

    func resume() {
        guard state == .paused else { return }
        state = .running
        pauseGate.resume()
        onStateChange?()
    }

    func togglePause() {
        if isPaused { resume() } else { pause() }
    }

    func cancel() {
        switch state {
        case .waiting:
            state = .cancelled
            releasePayload()
            onStateChange?()
        case .running, .paused:
            pauseGate.cancel()
            task?.cancel()
            onStateChange?()
        default:
            break
        }
    }
}
