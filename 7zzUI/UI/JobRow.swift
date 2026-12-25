//
//  JobRow.swift
//  7zzUI
//
//  A job in the main window's list, as the Name cell: what it is, a small
//  bar while it runs and a way to stop it. The Size and Kind columns say
//  how much and what is happening, so the row stays one line, like a
//  file being copied in a Finder list.
//

import AppKit
import SwiftUI

struct JobRow: View {
    let job: Job

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 16)
                .accessibilityHidden(true)

            Text(job.title)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 6)

            if job.state == .running || job.state == .paused {
                ProgressView(value: job.isPaused ? (job.fractionCompleted ?? 0) : job.fractionCompleted)
                    .progressViewStyle(.linear)
                    .controlSize(.small)
                    .frame(width: 80)
                    .accessibilityLabel(job.title)
            }

            if !job.isFinished {
                HStack(spacing: 4) {
                    if job.canPause {
                        Button(
                            job.isPaused ? "Resume" : "Pause",
                            systemImage: job.isPaused ? "play.circle.fill" : "pause.circle.fill"
                        ) {
                            job.togglePause()
                        }
                        .buttonStyle(.borderless)
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                    }

                    Button("Cancel", systemImage: "xmark.circle.fill") { job.cancel() }
                        .buttonStyle(.borderless)
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .help(job.skippedDetail ?? (job.currentPath.isEmpty ? job.statusLine : job.currentPath))
    }

    private var icon: String {
        switch job.state {
        case .waiting: "clock"
        case .running: job.isTest ? "checkmark.shield" : (job.isExtraction ? "arrow.down.document" : "archivebox")
        case .paused: "pause.circle"
        case .finished where job.testVerdict?.isHealthy == false: "exclamationmark.shield.fill"
        case .finished where job.finishedWithSkips: "exclamationmark.circle.fill"
        case .finished: job.isTest ? "checkmark.shield.fill" : "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .cancelled: "slash.circle"
        }
    }

    private var tint: Color {
        switch job.state {
        case .finished where job.testVerdict?.isHealthy == false: .orange
        case .finished where job.finishedWithSkips: .orange
        case .finished: .green
        case .failed: .red
        case .running: .accentColor
        default: .secondary
        }
    }
}

#if DEBUG
    #Preview("Running") {
        let job = Job(.extract(archive: URL(filePath: "/tmp/ProjectBackup.7z")))
        job.begin()
        job.totalBytes = 120_000_000
        job.completedBytes = 48_000_000
        return JobRow(job: job)
            .padding()
            .frame(width: 480)
    }

    #Preview("Finished") {
        let job = Job(.extract(archive: URL(filePath: "/tmp/Assets.zip")))
        job.begin()
        job.finish(ArchiveOutcome(files: 42, folders: 5, bytes: 18_400_000), at: URL(filePath: "/tmp/Assets"))
        return JobRow(job: job)
            .padding()
            .frame(width: 480)
    }
#endif
