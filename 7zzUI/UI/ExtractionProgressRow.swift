//
//  ExtractionProgressRow.swift
//  7zzUI
//
//  One Finder-style row in the extraction progress window.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// One Finder-style row: the archive's icon, what is happening and where,
/// a bar with its stop button beside it, and how far along it is.
///
/// Not `JobRow`: the main window's queue keeps finished jobs and shows
/// speed and the current file; this window follows the Finder instead.
struct ExtractionProgressRow: View {
    @Environment(AppModel.self) private var model
    let job: Job
    let isDefault: Bool
    @State private var headlineWidth: CGFloat?

    var body: some View {
        Group {
            if job.isFinished {
                problem
            } else {
                progress
            }
        }
        .task(id: job.id) { await loadIcon() }
    }

    /// Spacing measured against the Finder's copy window: SwiftUI's
    /// natural spacing put the bar about 7 pt further from the title and
    /// 5 pt further from the line below, and the row sat 8 pt lower.
    ///
    /// Both lines are 11 pt, as the Finder's are: at the body size the
    /// window read as a list rather than a progress panel. Measured on a
    /// 2x screenshot, its stop button is 8 pt from the bar and 12 pt from
    /// the edge, and the line below sits 8 pt under the bar.
    private var progress: some View {
        HStack(spacing: 12) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                Text(headline(fitting: headlineWidth))
                    .font(.subheadline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.width
                    } action: {
                        headlineWidth = $0
                    }

                ExtractionProgressLiveRow(
                    job: job,
                    fullHeadline: headline(fitting: nil),
                    detail: { self.detail })
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .padding(.top, 1)
        .padding(.bottom, 10)
    }

    /// A failure, or a finish with skipped entries, the way the Finder's
    /// window reports one: the item's icon with a warning badge, plain
    /// sentences rather than red text, and an OK to put it away.
    private var problem: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 32, height: 32)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .font(.system(size: 14))
                        .offset(x: 3, y: 3)
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                Text(problemMessage)
                    .fixedSize(horizontal: false, vertical: true)

                Text(problemReason)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(problemReason)

                HStack {
                    Spacer()
                    Button("OK") { model.dismissProgressJob(job) }
                        .keyboardShortcut(isDefault ? .defaultAction : nil)
                }
                .padding(.top, 4)
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 16)
        .padding(.vertical, 12)
    }

    /// The icon is looked up once, off the main actor: the file check and
    /// `icon(forFile:)` are disk I/O, and this view redraws on every
    /// progress tick. Until it arrives the type's icon stands in.
    @State private var fileIcon: NSImage?

    /// Finder icons by type, looked up once per type rather than on every
    /// progress tick for jobs that never load a file icon.
    private static var typeIcons: [String: NSImage] = [:]

    private var icon: NSImage { fileIcon ?? Self.typeIcon(for: job.request) }

    private static func typeIcon(for request: JobRequest) -> NSImage {
        let type: UTType
        switch request {
        case .extract(let archive, _, _):
            type = UTType(filenameExtension: archive.pathExtension) ?? .archive
        case .extractEntries(let selection):
            type =
                UTType(filenameExtension: (selection.archiveName as NSString).pathExtension) ?? .archive
        default:
            type = .archive
        }
        if let cached = typeIcons[type.identifier] { return cached }
        let image = NSWorkspace.shared.icon(for: type)
        typeIcons[type.identifier] = image
        return image
    }

    private func loadIcon() async {
        guard case .extract(let archive, _, _) = job.request else { return }
        let box = await Task.detached { () -> IconBox? in
            let path = archive.path(percentEncoded: false)
            // An archive that is gone (moved mid-job, or a preview's) gets a
            // blank page from the Finder's icon call; keep the type's icon,
            // which is what the Finder's window would show.
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            return IconBox(image: NSWorkspace.shared.icon(forFile: path))
        }.value
        if let box { fileIcon = box.image }
    }
}

/// The 15 Hz part of a row: progress, controls and the byte line. Keeping
/// this out of `ExtractionProgressRow` stops progress ticks from re-running
/// the headline measurement and type-icon lookup.
private struct ExtractionProgressLiveRow: View {
    let job: Job
    let fullHeadline: String
    let detail: () -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                ProgressView(value: job.isPaused ? (job.fractionCompleted ?? 0) : job.fractionCompleted)
                    .progressViewStyle(.linear)
                    .accessibilityLabel(fullHeadline)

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
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }

                    Button("Cancel", systemImage: "xmark.circle.fill") { job.cancel() }
                        .buttonStyle(.borderless)
                        .labelStyle(.iconOnly)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 14.5)
            .padding(.top, 0.5)
            .padding(.bottom, 1.5)

            Text(detail())
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}
