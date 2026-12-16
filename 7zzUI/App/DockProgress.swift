//
//  DockProgress.swift
//  7zzUI
//
//  The Dock icon's own progress bar, as the Finder shows for a copy: a thin
//  bar under the icon and the number of jobs waiting in its badge.
//

import AppKit
import Observation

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

    /// The job seen running last, kept after it leaves the queue so that a
    /// finish can still be told from a cancellation.
    private var watchedJob: Job?
    private var watchedState: Job.State?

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
            let job = queue.runningJob
            _ = queue.waitingCount
            _ = job?.state
            _ = job?.fractionCompleted
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.observe()
                self?.refresh()
            }
        }
    }

    private func refresh() {
        guard let app = NSApp else { return }
        // Before the running job is replaced: with one job at a time, the
        // next may already have started by the time this task runs.
        noteFinish(in: app)
        if let job = queue.runningJob {
            watchedJob = job
            watchedState = job.state
            show(job, in: app)
        } else {
            clear(in: app)
        }
    }

    /// Only a job that ends on its own asks for attention: a failure or a
    /// completion while the app is in the background is otherwise silent.
    private func noteFinish(in app: NSApplication) {
        defer {
            watchedJob = nil
            watchedState = nil
        }
        guard let job = watchedJob, watchedState == .running || watchedState == .paused else { return }
        guard job.state == .finished || job.state == .failed else { return }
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

    private func show(_ job: Job, in app: NSApplication) {
        let tile = app.dockTile
        let view = tileView ?? makeTileView(in: app)
        iconView?.image = app.applicationIconImage
        // An indeterminate bar only animates between start and stop.
        if let fraction = job.fractionCompleted {
            bar?.stopAnimation(nil)
            bar?.isIndeterminate = false
            bar?.doubleValue = fraction * 100
        } else {
            bar?.isIndeterminate = true
            bar?.startAnimation(nil)
        }
        tile.contentView = view
        let waiting = queue.waitingCount
        // The running job's own place, then whatever is behind it.
        tile.badgeLabel = waiting > 0 ? "\(waiting + 1)" : nil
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
