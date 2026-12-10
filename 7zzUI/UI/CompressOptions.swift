//
//  CompressOptions.swift
//  7zzUI
//
//  The archive's own settings, under the panel's name and folder.
//

import SwiftUI

/// The archive's own settings, under the panel's name and folder.
struct CompressOptions: View {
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
