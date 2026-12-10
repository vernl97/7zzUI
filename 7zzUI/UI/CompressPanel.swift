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
            DispatchQueue.main.async { [weak self, weak view] in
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
        // and `isExpanded` is not observable. Asking a few times a second
        // while the panel is up is cheap.
        expansionTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkExpansion() }
        }
        panel.beginSheetModal(for: window) { [self] response in
            expansionTimer?.invalidate()
            expansionTimer = nil
            defer { ended() }
            guard response == .OK, let chosen = panel.url else {
                model.compressionDraft = nil
                return
            }
            // A save panel is also a grant: remember it so the job does not
            // have to ask again for the same folder.
            FolderAccess.shared.grant(chosen.deletingLastPathComponent())
            draft.output = chosen
            // The panel only lets a taken name through after asking.
            draft.replacesExisting = FileManager.default.fileExists(
                atPath: chosen.path(percentEncoded: false))
            model.startCompression(draft)
        }
    }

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
        panel.nameFieldStringValue = draft.output.lastPathComponent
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

    /// Following the browser keeps the permission note about the folder the
    /// person is looking at, not the one the panel opened in.
    func panel(_ sender: Any, didChangeToDirectoryURL url: URL?) {
        guard let url else { return }
        draft.output = url.appending(component: draft.output.lastPathComponent)
    }
}

/// Whether the panel shows its browser, which moves its form left of centre.
@Observable
private final class PanelLayout {
    var isExpanded = false
}

/// The archive's own settings, under the panel's name and folder.
private struct CompressOptions: View {
    @Environment(AppModel.self) private var model
    @Bindable var draft: CompressionDraft
    let formatChanged: () -> Void
    let nameProfile: () -> Void
    @State private var showsAdvanced = false
    @State private var usesCustomVolume = false
    @State private var customVolumeText = "50"
    @State private var customVolumeUnit: VolumeUnit = .mb
    /// The widest label, so opening Advanced never shifts the rows above it.
    @State private var labelWidth = FormRow<EmptyView>.minLabelWidth

    /// Every label either grid can show.
    static let labels: [LocalizedStringKey] = [
        "Format:", "Preset:", "Password:", "Level:", "Method:", "Dictionary:",
        "Model size:", "Solid blocks:", "Threads:", "Volumes:", "Parameters:",
    ]
    let layout: PanelLayout

    static let collapsedWidth: CGFloat = 460

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
            FormRow("Format:") {
                Picker("Format:", selection: $draft.formatName) {
                    ForEach(draft.availableFormats, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
                .labelsHidden()
                .onChange(of: draft.formatName) { formatChanged() }
            }

            FormRow("Preset:") { profilePicker }

            FormRow("Password:") {
                if draft.supportsPassword {
                    // The title stays for VoiceOver; on screen the field
                    // is left blank like the panel's own, since the label
                    // beside it already says "Password:".
                    SecureField(
                        "Password:", text: $draft.password,
                        prompt: Text(verbatim: "")
                    )
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                } else {
                    Text("\(draft.formatName) archives cannot be encrypted.")
                        .foregroundStyle(.secondary)
                }
            }
            if draft.supportsHeaderEncryption {
                FormRow {
                    Toggle("Also hide the list of files", isOn: $draft.encryptsHeader)
                        .disabled(draft.password.isEmpty)
                }
            }

            if draft.needsPermission {
                FormRow {
                    Label(
                        "7zzUI will ask for permission to write here.",
                        systemImage: "lock.open"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            FormRow {
                // A disclosure, not a second chevron: the panel's own
                // chevron already means "show the browser".
                DisclosureGroup(isExpanded: advancedBinding) {
                } label: {
                    // The title toggles too, not only the arrow.
                    Text("Advanced")
                        .contentShape(.rect)
                        .onTapGesture { advancedBinding.wrappedValue.toggle() }
                }
            }

            if showsAdvanced {
                AdvancedSettings(draft: draft)
                FormRow("Volumes:") {
                    Picker("Volumes:", selection: volumeBinding) {
                        ForEach(VolumeSize.offered, id: \.bytes) { size in
                            Text(size.title).tag(VolumeChoice.preset(size.bytes))
                        }
                        Divider()
                        Text("Custom…").tag(VolumeChoice.custom)
                    }
                    .labelsHidden()
                }
                if usesCustomVolume {
                    FormRow {
                        HStack(spacing: 6) {
                            TextField("Size", text: $customVolumeText, prompt: Text("50"))
                                .textFieldStyle(.roundedBorder)
                                .labelsHidden()
                                .onChange(of: customVolumeText) { applyCustomVolume() }
                            Picker("Unit", selection: $customVolumeUnit) {
                                ForEach(VolumeUnit.allCases) { unit in
                                    Text(unit.title).tag(unit)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                            .onChange(of: customVolumeUnit) { applyCustomVolume() }
                        }
                    }
                    if VolumeSize.parse(customVolumeText, unit: customVolumeUnit) == nil {
                        FormRow {
                            Text("Enter a size greater than zero.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }
                FormRow("Parameters:") {
                    TextField(
                        "Parameters:", text: parametersBinding,
                        prompt: Text(verbatim: "f=BCJ2 hc=off")
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .labelsHidden()
                    .help("Extra 7-Zip -m switches separated by spaces, e.g. f=BCJ2 hc=off or tc=on")
                }
                FormRow { MemoryLine(estimate: draft.memory) }
            } else if draft.memory?.isExcessive() == true {
                // Collapsed, the estimate stays out of the way unless it
                // is a warning the person needs to see.
                FormRow { MemoryLine(estimate: draft.memory) }
            }
        }
        // Measures every label, the advanced ones too while hidden, so the
        // grid keeps a stable label column and opening Advanced never shifts
        // the rows above it.
        .background(alignment: .topLeading) {
            ZStack {
                ForEach(Self.labels.indices, id: \.self) { index in
                    Text(Self.labels[index]).fixedSize()
                }
            }
            .hidden()
            .onGeometryChange(for: CGFloat.self, of: \.size.width) {
                labelWidth = max(FormRow<EmptyView>.minLabelWidth, $0.rounded(.up))
            }
        }
        .environment(\.formLabelWidth, labelWidth)
        // Rows keep their place while the panel catches up with a new height.
        .frame(maxHeight: .infinity, alignment: .top)
        // With the browser shown, the panel's form sits left of centre.
        .offset(x: layout.isExpanded ? -47 : 0)
        // The panel pins the accessory to its leading edge at the accessory's
        // own width and centres its own form; collapsed, it is no narrower
        // than this. As wide as the panel, with the grid centred, the columns
        // line up with the "Save As:" and "Where:" rows. (Measured on the
        // macOS 26 panel, collapsed and with the browser shown.)
        .frame(minWidth: Self.collapsedWidth, maxWidth: .infinity)
        .padding(.vertical, 12)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The panel lives in another process and resizes for the accessory in
    /// jumps, so animating the accessory's height makes the whole sheet
    /// judder. Toggling without animation lets the panel resize once with
    /// the rows already in place.
    private var advancedBinding: Binding<Bool> {
        Binding(
            get: { showsAdvanced },
            set: { shown in
                withoutAnimation { showsAdvanced = shown }
            }
        )
    }

    private var volumeBinding: Binding<VolumeChoice> {
        Binding(
            get: { usesCustomVolume ? .custom : .preset(draft.volumeSize) },
            set: { choice in
                switch choice {
                case .preset(let bytes):
                    usesCustomVolume = false
                    draft.volumeSize = bytes
                case .custom:
                    if draft.volumeSize > 0 {
                        let (text, unit) = VolumeSize.decompose(draft.volumeSize)
                        customVolumeText = text
                        customVolumeUnit = unit
                    } else {
                        customVolumeText = "50"
                        customVolumeUnit = .mb
                        draft.volumeSize = VolumeSize.parse(customVolumeText, unit: customVolumeUnit) ?? 0
                    }
                    usesCustomVolume = true
                }
            }
        )
    }

    private func applyCustomVolume() {
        guard usesCustomVolume else { return }
        draft.volumeSize = VolumeSize.parse(customVolumeText, unit: customVolumeUnit) ?? 0
    }

    private var parametersBinding: Binding<String> {
        Binding(
            get: { draft.profile.parameters ?? "" },
            set: { draft.profile.parameters = $0.isEmpty ? nil : $0 }
        )
    }

    private func withoutAnimation(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }

    private var profilePicker: some View {
        HStack(spacing: 8) {
            Picker(
                "Preset",
                selection: Binding(
                    get: { draft.profileID },
                    set: { draft.choose($0) })
            ) {
                ForEach(CompressionProfile.builtIn) { profile in
                    Text(presetTitle(profile.displayName, for: profile.id)).tag(profile.id)
                }
                let saved = model.preferences.profiles.filter { !$0.isBuiltIn }
                if !saved.isEmpty {
                    Divider()
                    ForEach(saved) { profile in
                        Text(presetTitle("\(profile.name) (\(profile.format))", for: profile.id))
                            .tag(profile.id)
                    }
                }
            }
            .labelsHidden()

            Menu {
                Button("Save as Preset…") { nameProfile() }
                Button("Delete Preset", role: .destructive) {
                    model.preferences.deleteProfile(draft.profileID)
                    draft.choose(CompressionProfile.normal.id)
                }
                .disabled(model.preferences.profile(withID: draft.profileID).isBuiltIn)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Preset actions")
        }
    }

    /// The selected preset carries "modified" in the picker itself instead of
    /// a separate caption beside it.
    private func presetTitle(_ title: String, for id: CompressionProfile.ID) -> String {
        draft.isModified && id == draft.profileID
            ? String(localized: "\(title) (modified)")
            : title
    }
}

/// One row of the options grid: a grey, right-aligned label as in
/// the system save panel, and the control filling the rest. Without a label
/// the content sits under the controls, not under the labels.
private struct FormRow<Content: View>: View {
    @Environment(\.formLabelWidth) private var labelWidth
    let label: LocalizedStringKey?
    @ViewBuilder let content: Content

    init(_ label: LocalizedStringKey? = nil, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        GridRow {
            Group {
                if let label {
                    Text(label).foregroundStyle(.secondary)
                        .frame(width: labelWidth, alignment: .trailing)
                } else {
                    // A zero-size spacer, not `gridCellUnsizedAxes`: an
                    // unsized cell in this column shrank the whole grid to
                    // its ideal width and centred it.
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            .gridColumnAlignment(.trailing)
            content
                .stretchesControls()
                .frame(width: Self.controlWidth, alignment: .leading)
        }
    }

    // Measured on the macOS 26 panel, whose accessory is centred under its
    // own form: these put the labels' trailing edge and the controls' end on
    // the same lines as "Save As:" / "Where:" and their fields above.
    static var minLabelWidth: CGFloat { 87 }
    static var controlWidth: CGFloat { 231 }
}

extension EnvironmentValues {
    /// The label column's width, the same in every grid of the options.
    @Entry fileprivate var formLabelWidth: CGFloat = 87
}

extension View {
    /// Pop-ups and buttons span the column, as in the save panel; before
    /// macOS 26 they keep their fitted width.
    @ViewBuilder fileprivate func stretchesControls() -> some View {
        if #available(macOS 26.0, *) {
            buttonSizing(.flexible)
        } else {
            self
        }
    }
}

/// Level, method, dictionary, solid blocks, threads.
private struct AdvancedSettings: View {
    @Bindable var draft: CompressionDraft

    var body: some View {
        FormRow("Level:") {
            Picker("Level:", selection: $draft.profile.level) {
                ForEach(Self.levels, id: \.0) { level, title in
                    Text(title).tag(level)
                }
            }
            .labelsHidden()
        }

        if !draft.availableMethods.isEmpty {
            FormRow("Method:") {
                Picker("Method:", selection: methodBinding) {
                    ForEach(draft.availableMethods) { method in
                        Text(method.title).tag(method)
                    }
                }
                .labelsHidden()
            }
        }

        if let method = draft.profile.effectiveMethod, method.hasDictionary,
            !draft.availableMethods.isEmpty
        {
            let label: LocalizedStringKey = method == .ppmd ? "Model size:" : "Dictionary:"
            FormRow(label) {
                Picker(label, selection: $draft.profile.dictionary) {
                    Text("Default (\(Display.bytes(defaultDictionary ?? 0)))").tag(UInt64?.none)
                    ForEach(CompressionProfile.dictionaries(for: method), id: \.self) { size in
                        Text(Display.bytes(size)).tag(UInt64?.some(size))
                    }
                }
                .labelsHidden()
            }
        }

        if draft.formatName == "7z" {
            FormRow("Solid blocks:") {
                Picker("Solid blocks:", selection: $draft.profile.solid) {
                    ForEach(SolidMode.offered, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
            }
        }

        FormRow("Threads:") {
            Picker("Threads:", selection: $draft.profile.threads) {
                Text("Automatic (\(ProcessInfo.processInfo.activeProcessorCount))").tag(Int?.none)
                ForEach(1...max(1, ProcessInfo.processInfo.activeProcessorCount), id: \.self) { count in
                    Text("\(count)").tag(Int?.some(count))
                }
            }
            .labelsHidden()
        }
    }

    /// Choosing a method resets the dictionary: sizes do not carry over
    /// between LZMA and PPMd.
    private var methodBinding: Binding<CompressionMethod> {
        Binding(
            get: { draft.profile.effectiveMethod ?? draft.availableMethods[0] },
            set: { method in
                if method != draft.profile.effectiveMethod { draft.profile.dictionary = nil }
                draft.profile.method = method
            })
    }

    private var defaultDictionary: UInt64? {
        var probe = draft.profile
        probe.dictionary = nil
        return probe.effectiveDictionary
    }

    static let levels: [(Int, String)] = [
        (0, String(localized: "Store — no compression")), (1, String(localized: "Fastest")),
        (3, String(localized: "Fast")), (5, String(localized: "Normal")),
        (7, String(localized: "Maximum")), (9, String(localized: "Ultra")),
    ]
}

/// "About 1.2 GB to compress, 66 MB to open", and a warning when that is
/// more than the machine comfortably has.
private struct MemoryLine: View {
    let estimate: MemoryEstimate?

    var body: some View {
        if let estimate {
            let excessive = estimate.isExcessive()
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    if let threads = estimate.threads {
                        Text(
                            "About \(Display.bytes(estimate.compress)) of memory to compress with \(Display.count(UInt64(threads), .thread)), \(Display.bytes(estimate.decompress)) to extract."
                        )
                    } else {
                        Text(
                            "About \(Display.bytes(estimate.compress)) of memory to compress, \(Display.bytes(estimate.decompress)) to extract."
                        )
                    }
                    if excessive {
                        Text("That is more than this Mac can spare. Choose a smaller dictionary or fewer threads.")
                            .foregroundStyle(.orange)
                    }
                }
            } icon: {
                Image(systemName: excessive ? "exclamationmark.triangle.fill" : "memorychip")
                    .foregroundStyle(excessive ? Color.orange : Color.secondary)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

private enum VolumeChoice: Hashable {
    case preset(UInt64)
    case custom
}

nonisolated enum VolumeUnit: String, CaseIterable, Identifiable, Sendable {
    case kb
    case mb
    case gb

    var id: String { rawValue }

    var multiplier: UInt64 {
        switch self {
        case .kb: 1 << 10
        case .mb: 1 << 20
        case .gb: 1 << 30
        }
    }

    var title: String {
        switch self {
        case .kb: "KB"
        case .mb: "MB"
        case .gb: "GB"
        }
    }
}

/// Volume sizes people actually need: media that still exists, and the
/// FAT32 file size limit that still bites.
nonisolated struct VolumeSize: Sendable {
    let bytes: UInt64
    let title: String

    static let offered: [VolumeSize] = [
        VolumeSize(bytes: 0, title: String(localized: "No — one file")),
        VolumeSize(bytes: 10 << 20, title: "10 MB"),
        VolumeSize(bytes: 100 << 20, title: "100 MB"),
        VolumeSize(bytes: 650 << 20, title: "650 MB (CD)"),
        VolumeSize(bytes: 700 << 20, title: "700 MB (CD)"),
        VolumeSize(bytes: 1 << 30, title: "1 GB"),
        VolumeSize(bytes: 4095 << 20, title: "4 GB (FAT32 limit)"),
        VolumeSize(bytes: 4_480 << 20, title: "4.7 GB (DVD)"),
    ]

    static func parse(_ text: String, unit: VolumeUnit) -> UInt64? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        guard let value = Double(normalized), value.isFinite, value > 0 else { return nil }
        let raw = value * Double(unit.multiplier)
        guard raw.isFinite, raw >= 1, raw < Double(UInt64.max) else { return nil }
        return UInt64(raw.rounded())
    }

    static func decompose(_ bytes: UInt64) -> (String, VolumeUnit) {
        let unit: VolumeUnit =
            if bytes.isMultiple(of: 1 << 30) {
                .gb
            } else if bytes >= (1 << 20) {
                .mb
            } else {
                .kb
            }
        if bytes.isMultiple(of: unit.multiplier) {
            return ("\(bytes / unit.multiplier)", unit)
        }
        let value = Double(bytes) / Double(unit.multiplier)
        return (String(format: "%.2f", value), unit)
    }
}
