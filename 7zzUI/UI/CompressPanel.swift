//
//  CompressPanel.swift
//  7zzUI
//
//  Format, profile, destination, password — the whole of "make me an
//  archive". The destination is the system save panel itself, browser and
//  all, as in every other Mac app; the archive's own settings ride along in
//  its accessory area. The advanced settings are there for whoever wants
//  them and out of the way for everyone else.
//

import SevenZipCore
import SwiftUI

/// Shows the save panel as a sheet on the window this sits in whenever the
/// model has a compression draft, and hands the draft back when it closes.
///
/// A hand-built sheet only ever looked like the save panel: its chevron could
/// not open the browser the real one has.
struct CompressPanelPresenter: NSViewRepresentable {
    let draft: CompressionDraft?
    let model: AppModel

    func makeNSView(context: Context) -> NSView {
        let view = HostView()
        view.onWindow = { [weak coordinator = context.coordinator] view in
            coordinator?.present(in: view)
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.draft = draft
        coordinator.model = model
        // On a cold launch from the Finder the view is not in a window yet;
        // HostView calls back once it is.
        coordinator.present(in: view)
    }

    /// Reports when the view lands in a window, which `updateNSView` can run
    /// ahead of.
    private final class HostView: NSView {
        var onWindow: ((NSView) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { onWindow?(self) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var presented: CompressPanel?
        var scheduledDraft: CompressionDraft?
        var draft: CompressionDraft?
        var model: AppModel?

        func present(in view: NSView) {
            guard let draft, let model, model.compressionDraft === draft,
                presented?.draft !== draft,
                scheduledDraft !== draft,
                view.window != nil
            else { return }
            scheduledDraft = draft
            Task { @MainActor [weak self, weak view] in
                guard let self else { return }
                if self.scheduledDraft === draft { self.scheduledDraft = nil }
                guard let view, let window = view.window,
                    self.draft === draft,
                    let model = self.model, model.compressionDraft === draft,
                    self.presented?.draft !== draft
                else { return }
                let panel = CompressPanel(draft: draft, model: model)
                self.presented = panel
                panel.begin(on: window) { [weak self] in
                    if self?.presented === panel { self?.presented = nil }
                }
            }
        }
    }
}

/// One save panel for one draft: keeps the draft's file name, folder and
/// format in step with the panel while it is open.
final class CompressPanel: NSObject, NSOpenSavePanelDelegate {
    let draft: CompressionDraft
    private let model: AppModel
    private let panel = NSSavePanel()
    private let layout = PanelLayout()
    private var options: NSView?
    // Nonisolated so deinit can remove it; the notification itself is
    // delivered on the main queue.
    nonisolated(unsafe) private var resizeObserver: NSObjectProtocol?
    private var expansionTimer: Timer?

    init(draft: CompressionDraft, model: AppModel) {
        self.draft = draft
        self.model = model
        super.init()

        panel.nameFieldStringValue = draft.output.lastPathComponent
        panel.directoryURL = draft.output.deletingLastPathComponent()
        panel.canCreateDirectories = true
        panel.showsTagField = false
        // The format pop-up below owns the extension; the panel should not
        // second-guess it.
        panel.allowsOtherFileTypes = true
        panel.isExtensionHidden = false
        panel.prompt = String(localized: "Compress")
        panel.delegate = self

        let options = NSHostingView(
            rootView: CompressOptions(
                draft: draft,
                formatChanged: { [weak self] in self?.formatChanged() },
                nameProfile: { [weak self] in self?.nameProfile() },
                layout: layout
            )
            .environment(model))
        // Its height follows the advanced settings; its width follows the
        // panel, which widens it when the browser shows.
        options.sizingOptions = [.intrinsicContentSize]
        options.autoresizingMask = [.width]
        panel.accessoryView = options
        self.options = options
    }

    func begin(on window: NSWindow, ended: @escaping () -> Void) {
        // The panel widens the accessory when the browser opens but leaves
        // it wide when it closes, so its width cannot tell the two apart;
        // and `isExpanded` is not observable. The browser toggling resizes
        // the panel, so that says when to look.
        resizeObserver = Self.observeResize(of: panel) { [weak self] in self?.checkExpansion() }
        // The panel lives in another process, which sends its size and its
        // state separately, so a rare look catches a state that comes last.
        // The tolerance lets the system fold it into another wake-up.
        let timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkExpansion() }
        }
        timer.tolerance = 0.5
        expansionTimer = timer
        panel.beginSheetModal(for: window) { [self] response in
            stopObserving()
            defer { ended() }
            // Now rather than when the job starts: a draft still set once this
            // sheet has ended would be shown again.
            if model.compressionDraft === draft { model.compressionDraft = nil }
            guard response == .OK, let chosen = panel.url else { return }
            // A save panel is also a grant: remember it so the job does not
            // have to ask again for the same folder. The grant's slow sandbox
            // work runs off the main actor; the job waits for it below.
            Task { @MainActor in
                await FolderAccess.shared.grant(chosen.deletingLastPathComponent())
                // The panel only lets a taken name through after asking.
                let exists = await Task.detached(priority: .utility) {
                    FileManager.default.fileExists(atPath: chosen.path(percentEncoded: false))
                }.value
                draft.accept(chosen, exists: exists)
                model.startCompression(draft)
            }
        }
        // A panel that opens with its browser showing has its size already
        // and announces nothing.
        checkExpansion()
    }

    static func observeResize(of panel: NSWindow, onChange: @escaping @MainActor () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: panel, queue: .main
        ) { _ in
            MainActor.assumeIsolated { onChange() }
        }
    }

    private func stopObserving() {
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        resizeObserver = nil
        expansionTimer?.invalidate()
        expansionTimer = nil
    }

    deinit { if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) } }

    private func checkExpansion() {
        let expanded = panel.isExpanded
        guard expanded != layout.isExpanded else { return }
        layout.isExpanded = expanded
        // Collapsed again, the panel narrows only if the accessory does.
        if !expanded, let options, options.frame.width > CompressOptions.collapsedWidth {
            options.setFrameSize(
                NSSize(
                    width: CompressOptions.collapsedWidth,
                    height: options.frame.height))
        }
    }

    /// The panel's name field, in the panel's current folder.
    private var currentOutput: URL {
        let folder = panel.directoryURL ?? draft.output.deletingLastPathComponent()
        let name = panel.nameFieldStringValue
        return folder.appending(component: name.isEmpty ? draft.output.lastPathComponent : name)
    }

    /// A new format renames the file to match, keeping what was typed.
    private func formatChanged() {
        draft.output = currentOutput
        draft.formatChanged()
        let name = draft.output.lastPathComponent
        panel.nameFieldStringValue = name
        Task {
            await draft.naming?.value
            // Taken, so numbered, unless something else was typed meanwhile.
            guard panel.nameFieldStringValue == name else { return }
            panel.nameFieldStringValue = draft.output.lastPathComponent
        }
    }

    /// The panel is the sheet here, so the naming alert hangs off it.
    private func nameProfile() {
        let current = model.preferences.profile(withID: draft.profileID)
        let alert = NSAlert()
        alert.messageText = String(localized: "Save Preset")
        alert.informativeText = String(
            localized:
                "Format, level, method, dictionary, solid blocks and threads are saved. A preset with the same name is replaced."
        )
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let field = NSTextField(string: current.isBuiltIn ? "" : current.name)
        field.placeholderString = String(localized: "Name")
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 22)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: panel) { [draft] response in
            guard response == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { draft.saveProfile(named: name) }
        }
    }

    // MARK: NSOpenSavePanelDelegate

    /// Completes a bare name before the panel looks whether it is taken.
    /// `allowsOtherFileTypes` leaves the extension to whoever types.
    func panel(_ sender: Any, userEnteredFilename filename: String, confirmed okFlag: Bool) -> String? {
        draft.completedFileName(filename)
    }

    /// Keeps the panel open, with the reason, while the options below do not
    /// add up.
    func panel(_ sender: Any, validate url: URL) throws {
        if let problem = draft.problem { throw CompressionDraftProblem(message: problem) }
    }

    /// Following the browser keeps the permission note about the folder the
    /// person is looking at, not the one the panel opened in.
    func panel(_ sender: Any, didChangeToDirectoryURL url: URL?) {
        guard let url else { return }
        draft.output = url.appending(component: draft.output.lastPathComponent)
    }
}

/// What the panel shows when its options cannot be used as they are.
private struct CompressionDraftProblem: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
