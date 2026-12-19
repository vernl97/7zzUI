//
//  DockProgress.swift
//  7zzUI
//
//  The Dock icon's own progress bar, as the Finder shows for a copy: a thin
//  bar under the icon and the number of jobs waiting in its badge.
//

import AppKit
import Observation

/// A running job's contribution to the Dock tile, detached from `Job` so the
/// aggregation and finish tracking can be tested without an `NSApplication`.
nonisolated struct DockProgressJob: Equatable {
    enum Phase: Equatable {
        case waiting
        case running
        case paused
        case finished
        case failed
        case cancelled
    }

    let id: UUID
    let phase: Phase
    let fraction: Double?
    let totalBytes: UInt64
    let completedBytes: UInt64

    init(
        id: UUID = UUID(), phase: Phase, fraction: Double? = nil, totalBytes: UInt64 = 0,
        completedBytes: UInt64 = 0
    ) {
        self.id = id
        self.phase = phase
        self.fraction = fraction
        self.totalBytes = totalBytes
        self.completedBytes = completedBytes
    }

    var isActive: Bool { phase == .running || phase == .paused }

    @MainActor
    init(_ job: Job) {
        let phase: Phase =
            switch job.state {
            case .waiting: .waiting
            case .running: .running
            case .paused: .paused
            case .finished: .finished
            case .failed: .failed
            case .cancelled: .cancelled
            }
        self.init(
            id: job.id,
            phase: phase,
            fraction: job.fractionCompleted,
            totalBytes: job.totalBytes,
            completedBytes: job.completedBytes)
    }
}

/// What the Dock tile shows now: combined progress across active jobs and
/// the badge count for everything active or waiting.
nonisolated struct DockProgressMetrics: Equatable {
    let activeCount: Int
    let waitingCount: Int
    /// 0…1, or nil while any active job is indeterminate (or none is active).
    let fraction: Double?
    let isIndeterminate: Bool

    var badgeLabel: String? {
        guard activeCount > 0 else { return nil }
        return "\(waitingCount + activeCount)"
    }

    init(jobs: [DockProgressJob], waitingCount: Int) {
        let active = jobs.filter(\.isActive)
        activeCount = active.count
        self.waitingCount = max(0, waitingCount)
        guard !active.isEmpty else {
            fraction = nil
            isIndeterminate = false
            return
        }
        guard active.allSatisfy({ $0.fraction != nil }) else {
            fraction = nil
            isIndeterminate = true
            return
        }
        isIndeterminate = false
        let totalBytes = active.reduce(0.0) { $0 + Double($1.totalBytes) }
        if active.allSatisfy({ $0.totalBytes > 0 }), totalBytes > 0 {
            let completed = active.reduce(0.0) { $0 + Double($1.completedBytes) }
            fraction = min(1, max(0, completed / totalBytes))
        } else {
            let average = active.reduce(0.0) { $0 + ($1.fraction ?? 0) } / Double(active.count)
            fraction = min(1, max(0, average))
        }
    }
}

/// Remembers which jobs were active last time, so a job that ends on its own
/// after the app went inactive asks for attention once. Only IDs and phases
/// are kept, never job references.
nonisolated struct DockProgressFinishTracker {
    private var activePhases: [UUID: DockProgressJob.Phase] = [:]

    mutating func update(with jobs: [DockProgressJob]) -> [UUID] {
        let byID = Dictionary(
            jobs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var ended: [UUID] = []
        for (id, phase) in activePhases where phase == .running || phase == .paused {
            guard let job = byID[id] else { continue }
            if job.phase == .finished || job.phase == .failed {
                ended.append(id)
            }
        }
        activePhases = Dictionary(
            jobs.filter(\.isActive).map { ($0.id, $0.phase) },
            uniquingKeysWith: { _, new in new })
        return ended.sorted { $0.uuidString < $1.uuidString }
    }

    var isEmpty: Bool { activePhases.isEmpty }
}

/// Mirrors the queue on the Dock tile, from launch to quit.
///
/// Observation is re-armed by hand: `withObservationTracking` fires once per
/// change, so each callback starts the next observation before reading the
/// queue again. Only the app delegate starts this; the Dock tile needs an
/// `NSApplication`, which the test host does not always have.
@MainActor
final class DockProgress {
    private let queue: JobQueue
    private let preferences: Preferences
    private var finishTracker = DockProgressFinishTracker()

    private var tileView: NSView?
    private var iconView: NSImageView?
    private var bar: NSProgressIndicator?

    init(queue: JobQueue? = nil) {
        let queue = queue ?? AppModel.shared.queue
        self.queue = queue
        self.preferences = queue.preferences
    }

    func start() {
        guard NSApp != nil else { return }
        refresh()
        observe()
    }

    private func observe() {
        withObservationTracking {
            _ = queue.jobs
            _ = queue.waitingCount
            for job in queue.jobs {
                _ = job.state
                _ = job.fractionCompleted
                _ = job.totalBytes
                _ = job.completedBytes
            }
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.observe()
                self?.refresh()
            }
        }
    }

    private func refresh() {
        guard let app = NSApp else { return }
        let jobs = queue.jobs.map(DockProgressJob.init)
        let metrics = DockProgressMetrics(jobs: jobs, waitingCount: queue.waitingCount)
        let ended = finishTracker.update(with: jobs)
        if !ended.isEmpty {
            noteFinish(in: app)
        }
        if metrics.activeCount > 0 {
            show(metrics, in: app)
        } else {
            clear(in: app)
        }
    }

    /// Only a job that ends on its own asks for attention: a failure or a
    /// completion while the app is in the background is otherwise silent.
    private func noteFinish(in app: NSApplication) {
        guard !app.isActive else { return }
        // A hidden Dock icon cannot show an attention request; progress is
        // surfaced in the progress window instead.
        guard !isDockIconHidden else { return }
        app.requestUserAttention(.informationalRequest)
    }

    private var isDockIconHidden: Bool {
        DockProgressFallback.hidesDockIcon(
            for: preferences.dockVisibility,
            configurationWindowCount: ConfigurationWindowTracker.shared.visibleCount)
    }

    private func show(_ metrics: DockProgressMetrics, in app: NSApplication) {
        let tile = app.dockTile
        let view = tileView ?? makeTileView(in: app)
        iconView?.image = app.applicationIconImage
        // An indeterminate bar only animates between start and stop.
        if let fraction = metrics.fraction {
            bar?.stopAnimation(nil)
            bar?.isIndeterminate = false
            bar?.doubleValue = fraction * 100
        } else {
            bar?.isIndeterminate = true
            bar?.startAnimation(nil)
        }
        tile.contentView = view
        tile.badgeLabel = metrics.badgeLabel
        tile.display()
    }

    private func clear(in app: NSApplication) {
        bar?.stopAnimation(nil)
        let tile = app.dockTile
        tile.contentView = nil
        tile.badgeLabel = nil
        tile.display()
    }

    private func makeTileView(in app: NSApplication) -> NSView {
        let size = NSSize(width: 128, height: 128)
        let view = NSView(frame: NSRect(origin: .zero, size: size))

        let icon = NSImageView(image: app.applicationIconImage)
        icon.frame = view.bounds
        icon.imageScaling = .scaleProportionallyUpOrDown
        view.addSubview(icon)
        iconView = icon

        let bar = NSProgressIndicator(frame: NSRect(x: 8, y: 8, width: 112, height: 12))
        bar.controlSize = .small
        bar.style = .bar
        bar.minValue = 0
        bar.maxValue = 100
        bar.isIndeterminate = true
        view.addSubview(bar)
        self.bar = bar

        tileView = view
        return view
    }
}
