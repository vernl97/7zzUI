//
//  SettingsFormatsTab.swift
//  7zzUI
//
//  The archive formats 7zzUI opens by default.
//

import SwiftUI
import UniformTypeIdentifiers

struct SettingsFormatsTab: View {
    @Binding var picked: Set<String>
    let handlers: [String: Handler]
    @Binding var isApplying: Bool
    /// False until the system has said which formats are ours.
    let isLoaded: Bool
    let handlersChanged: ([String: Handler]) -> Void
    @State private var refusal: String?

    struct Handler: Sendable {
        let isOurs: Bool
    }

    static func currentHandlers() async -> [String: Handler] {
        await DefaultArchiveApp.defaultFlags().mapValues { Handler(isOurs: $0) }
    }

    /// Formats 7zzUI opens now. The table starts from these and the person
    /// ticks or unticks; nothing changes until Apply, because every change
    /// costs a system confirmation.
    private var alreadyOurs: Set<String> {
        Set(handlers.filter { $0.value.isOurs }.keys)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsListSection(title: Text("Open these archives with 7zzUI:"), height: 330) {
                if isLoaded {
                    formatsTable
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } buttons: {
                Button("Select All") { picked = Set(DefaultArchiveApp.allFormats.map(\.id)) }
                    .disabled(isApplying || !isLoaded)
                Button("Deselect All") { picked = [] }
                    .disabled(isApplying || !isLoaded)
                Spacer()
                Button("Apply") { applyPicked() }
                    .disabled(picked == alreadyOurs || isApplying || !isLoaded)
            }
            Group {
                if let refusal {
                    Label(refusal, systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                } else {
                    Text("macOS asks you to confirm each archive type separately.")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SettingsMetrics.margin)
            .padding(.bottom, SettingsMetrics.margin)
        }
        .padding(.top, SettingsMetrics.margin)
        .frame(width: SettingsMetrics.width)
    }

    private var formatsTable: some View {
        Table(DefaultArchiveApp.allFormats) {
            TableColumn("Format") { format in
                Toggle(format.name, isOn: $picked[member: format.id])
                    .disabled(isApplying)
            }
            TableColumn("Extensions") { format in
                Text(format.extensions)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .tableStyle(.bordered(alternatesRowBackgrounds: false))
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
            handlersChanged(await Self.currentHandlers())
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
