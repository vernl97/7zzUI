//
//  SettingsGeneralTab.swift
//  7zzUI
//
//  Appearance, the archive formats 7zzUI opens by default, and what opening
//  an archive from the Finder does.
//

import AppKit
import SevenZipCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsGeneralTab: View {
    @Bindable var preferences: Preferences
    @Binding var picked: Set<String>
    @Binding var handlers: [String: Handler]
    @Binding var isApplying: Bool
    let isLoaded: Bool
    let handlersChanged: ([String: Handler]) -> Void
    @State private var refusal: String?
    @Bindable private var updater = Updater.shared

    struct Handler: Sendable {
        let isOurs: Bool
    }

    static func currentHandlers() async -> [String: Handler] {
        let flags = await DefaultArchiveApp.defaultFlags()
        return flags.mapValues { Handler(isOurs: $0) }
    }

    /// Formats 7zzUI opens now. The table starts from these and the person
    /// ticks or unticks; nothing changes until Apply, because every change
    /// costs a system confirmation.
    private var alreadyOurs: Set<String> {
        Set(handlers.filter { $0.value.isOurs }.keys)
    }

    var body: some View {
        Form {
            Section {
                // A menu row like the pickers below it: a segmented control
                // in a grouped form never filled its row and left a gap.
                Picker("Appearance", selection: $preferences.appearance) {
                    ForEach(AppearanceChoice.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
            }

            Section {
                Picker("Dock icon", selection: $preferences.dockVisibility) {
                    ForEach(DockVisibility.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
            } footer: {
                Text(preferences.dockVisibility.detail)
            }

            Section {
                formatsTable
            } header: {
                Text("Open archives with")
            } footer: {
                Text(
                    "macOS asks you to confirm each archive type separately. Unticked formats go back to the app that opened them before."
                )
            }

            Section {
                Picker("Open from Finder", selection: $preferences.openAction) {
                    ForEach(OpenAction.allCases) { action in
                        Text(action.title).tag(action)
                    }
                }
            } header: {
                Text("Opening")
            } footer: {
                Text(
                    "Items dropped on the window are gathered to extract or compress. File › Open… always shows contents."
                )
            }

            Section {
                Toggle(
                    "Bring 7zzUI to the front when a task starts",
                    isOn: $preferences.bringToFrontOnTaskStart)
            } footer: {
                Text(
                    "Compression and extraction bring 7zzUI and its window forward, even when they start from the Finder."
                )
            }

            if updater.isAvailable {
                Section("Updates") {
                    Toggle(
                        "Check for updates automatically",
                        isOn: $updater.automaticallyChecksForUpdates)
                    Button("Check Now") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates)
                }
            }
        }
        .formStyle(.grouped)
    }

    /// A nested container: the form's corner on macOS 26, a fixed one before it.
    private var containerShape: AnyShape {
        if #available(macOS 26, *) {
            AnyShape(ConcentricRectangle(corners: .concentric(minimum: 10), isUniform: true))
        } else {
            AnyShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private var formatsTable: some View {
        if !isLoaded && handlers.isEmpty {
            return AnyView(
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .frame(height: 320))
        }
        let alternatingColors = NSColor.alternatingContentBackgroundColors
        let formats = Array(DefaultArchiveApp.allFormats.enumerated())
        return AnyView(
            VStack(alignment: .leading, spacing: 12) {
                // Form(.grouped) disables scrolling on any nested Table on macOS even
                // with .scrollDisabled(false), so we render the table inside a
                // ScrollView that reliably keeps its vertical scroller.
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Color.clear.frame(width: 24, height: 1)
                        Divider().frame(height: 14)
                        Text("Format")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Divider().frame(height: 14)
                        Text("Extensions")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: 170, alignment: .leading)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color(nsColor: .controlBackgroundColor))

                    Divider()

                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(formats, id: \.element.id) { index, format in
                                HStack(spacing: 8) {
                                    Toggle(
                                        format.name,
                                        isOn: $picked[member: format.id]
                                    )
                                    .labelsHidden()
                                    .disabled(isApplying || !isLoaded)
                                    .frame(width: 24, alignment: .center)

                                    Text(format.name)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .accessibilityHidden(true)

                                    Text(format.extensions)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                        .frame(width: 170, alignment: .leading)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color(nsColor: alternatingColors[index % alternatingColors.count]))
                            }
                        }
                    }
                    .scrollDisabled(false)
                    .scrollIndicators(.visible)
                }
                .frame(height: 320)
                .clipShape(containerShape)
                .overlay {
                    containerShape.stroke(Color(nsColor: .separatorColor), lineWidth: 1)
                }
                if let refusal {
                    Label(refusal, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .symbolRenderingMode(.multicolor)
                }
                HStack {
                    Button("Select All") { picked = Set(DefaultArchiveApp.allFormats.map(\.id)) }
                        .disabled(isApplying || !isLoaded)
                    Button("Deselect All") { picked = [] }
                        .disabled(isApplying || !isLoaded)
                    Spacer()
                    Button("Apply") { applyPicked() }
                        .disabled(!isLoaded || picked == alreadyOurs || isApplying)
                }
            })
    }

    private func applyPicked() {
        let formats = DefaultArchiveApp.allFormats
        let take = formats.filter { picked.contains($0.id) && !alreadyOurs.contains($0.id) }
        let give = formats.filter { !picked.contains($0.id) && alreadyOurs.contains($0.id) }
        isApplying = true
        Task {
            var refused: [UTType] = []
            for format in take { refused += await DefaultArchiveApp.makeDefault(format) }
            for format in give { refused += await DefaultArchiveApp.release(format) }
            let updated = await Self.currentHandlers()
            handlersChanged(updated)
            isApplying = false
            if !refused.isEmpty {
                let names = refused.map { $0.preferredFilenameExtension.map { ".\($0)" } ?? $0.identifier }
                refusal = String(
                    localized: "macOS did not let 7zzUI change these: \(names.formatted(.list(type: .and))).")
            } else {
                refusal = nil
            }
        }
    }
}
