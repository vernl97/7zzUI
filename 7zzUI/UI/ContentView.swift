//
//  ContentView.swift
//  7zzUI
//
//  The one window. Empty, it is a single place to drop things on. Once
//  something is gathered it becomes one Finder-style list: archives to
//  extract, items to compress, and the queue, with the buttons that start
//  things in a bar along the bottom. Nothing starts until one is pressed.
//
//  While a drag is over the window it splits in two, so the person picks
//  extract or compress by where they let go instead of by which of two
//  permanent panes they aimed at.
//

import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dropSide: DropSide?
    @State private var width: CGFloat = 0
    @State private var showsWelcome = false

    private var isEmpty: Bool {
        model.stagedArchives.isEmpty && model.stagedItems.isEmpty && model.queue.jobs.isEmpty
    }

    var body: some View {
        @Bindable var model = model

        Group {
            if isEmpty { EmptyState() } else { MainList() }
        }
        .frame(minWidth: 520, minHeight: 400)
        .overlay {
            if let dropSide {
                DropOverlay(side: dropSide)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: dropSide)
        .animation(reduceMotion ? nil : .default, value: isEmpty)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            width = $0
        }
        // Item providers rather than `dropDestination(for:)`: a Finder drag
        // arrives as `public.file-url` plus a sandbox extension for each
        // item, and this is the path that hands both over intact. One
        // delegate for the whole window, choosing by location, because
        // nested targets that appear mid-drag hand `isTargeted` back and
        // forth and flicker.
        .onDrop(of: [.fileURL], delegate: WindowDropDelegate(width: width, side: $dropSide, model: model))
        .navigationSubtitle(subtitle)
        // Nothing gathered: the title would only name the app over an empty
        // window, as a blank Finder window has none. It comes back with the
        // count under it, which is what it is there to carry. The window
        // keeps its name for the Window menu and Mission Control.
        .hidesTitle(subtitle.isEmpty)
        .hidesToolbarBackground(isEmpty)
        .toolbar {
            if #available(macOS 26, *) {
                ToolbarSpacer(.flexible)
            }
            // Named, not left automatic: without the title the automatic
            // placement slides up against the traffic lights.
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Open…", systemImage: "folder") {
                    model.chooseArchivesToBrowse()
                }
                .help("Look inside an archive")
                Button("Extract…", systemImage: "arrow.down.document") {
                    model.chooseArchivesToExtract()
                }
                .help("Extract")
                Button("Compress…", systemImage: "archivebox") {
                    model.chooseItemsToCompress()
                }
                .help("Compress")
                Menu("More", systemImage: "ellipsis") {
                    Button("Test Archive…") { model.chooseArchivesToTest() }
                    Button("Checksums…") { model.chooseItemsForChecksums() }
                }
            }
        }
        // Until this sheet closes, later prompts for this window wait in
        // AppModel's queue, so a concurrent job's continuation is not lost.
        .sheet(item: $model.mainPasswordPrompt) { PasswordSheet(prompt: $0) }
        // The system save panel, not a SwiftUI sheet: see CompressPanel.
        .background {
            CompressPanelPresenter(draft: model.compressionDraft, model: model)
        }
        .sheet(item: $model.shownTestReport) { report in
            TestReportView(report: report) { model.shownTestReport = nil }
        }
        // The first time the window opens, however the app was launched.
        .sheet(isPresented: $showsWelcome) { WelcomeView() }
        .onAppear {
            model.setMainWindowOpen(true)
            showsWelcome = !model.preferences.hasShownWelcome
        }
        .onDisappear {
            model.setMainWindowOpen(false)
        }
    }

    /// What is gathered, under the title, the way the Finder puts a
    /// folder's item count there.
    private var subtitle: String {
        var parts: [String] = []
        if !model.stagedArchives.isEmpty {
            parts.append(
                String(
                    AttributedString(localized: "^[\(model.stagedArchives.count) archive](inflect: true)").characters))
        }
        if !model.stagedItems.isEmpty {
            parts.append(
                String(AttributedString(localized: "^[\(model.stagedItems.count) item](inflect: true)").characters))
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Dropping

private enum DropSide {
    /// Archives are gathered to extract; anything else, which cannot be
    /// extracted, is set aside to compress — what a drop always did.
    case extract
    /// Everything, archives included, goes into a new archive.
    case compress
}

private struct WindowDropDelegate: DropDelegate {
    let width: CGFloat
    @Binding var side: DropSide?
    let model: AppModel

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.fileURL])
    }

    func dropEntered(info: DropInfo) {
        side = side(at: info.location)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let current = side(at: info.location)
        if side != current { side = current }
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        side = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let target = side(at: info.location)
        side = nil
        let providers = info.itemProviders(for: [.fileURL])
        Task {
            let urls = await fileURLs(from: providers)
            switch target {
            case .extract: await model.acceptDrop(urls)
            case .compress: model.stage(urls)
            }
        }
        return true
    }

    private func side(at location: CGPoint) -> DropSide {
        location.x < width / 2 ? .extract : .compress
    }
}

/// The window, split in two under a drag.
private struct DropOverlay: View {
    let side: DropSide

    var body: some View {
        HStack(spacing: 12) {
            DropChoice(
                title: "Extract", subtitle: "Gather archives to extract",
                symbol: "arrow.down.document", isActive: side == .extract)
            DropChoice(
                title: "Compress", subtitle: "Gather into a new archive",
                symbol: "archivebox", isActive: side == .compress)
        }
        .padding(16)
        .background(.regularMaterial)
        .accessibilityHidden(true)
    }
}

private struct DropChoice: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let symbol: String
    let isActive: Bool

    /// The two targets are a drop boundary, the one frame here that has a
    /// job. On macOS 26 and later their corners follow the window's, which
    /// macOS 27 made tighter, instead of a radius of our own.
    var body: some View {
        if #available(macOS 26, *) {
            framed(in: ConcentricRectangle(corners: .concentric(minimum: 12), isUniform: false))
        } else {
            framed(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private func framed<S: Shape>(in shape: S) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(isActive ? Color.accentColor : .secondary)
            Text(title)
                .font(.title3.weight(.semibold))
            Text(subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isActive ? Color.accentColor.opacity(0.12) : .clear, in: shape)
        .overlay {
            // A stroke inset by half its width, as `strokeBorder` would
            // draw it: the concentric shape cannot be inset itself.
            if isActive {
                shape.stroke(Color.accentColor, lineWidth: 2)
                    .padding(1)
            } else {
                shape.stroke(.tertiary, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .padding(0.75)
            }
        }
    }
}

// MARK: - Empty

/// Nothing gathered, nothing queued: one quiet invitation to drop.
private struct EmptyState: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Laid out by hand: `ContentUnavailableView` keeps a fixed gap
        // between icon and title that read as too loose without a
        // description under it.
        VStack(spacing: 6) {
            Image(systemName: "archivebox")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text("Drop files here")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack {
                Button("Add Archives…") { model.chooseArchivesToStage() }
                    .help("Click to choose archives to extract")
                Button("Add Files…") { model.chooseItemsToStage() }
                    .help("Click to choose files and folders to archive")
            }
            .padding(.top, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
