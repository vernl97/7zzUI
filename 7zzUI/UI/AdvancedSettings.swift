//
//  AdvancedSettings.swift
//  7zzUI
//
//  Level, method, dictionary, solid blocks, threads.
//

import SevenZipCore
import SwiftUI

/// Level, method, dictionary, solid blocks, threads.
struct AdvancedSettings: View {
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
                Picker("Method:", selection: $draft.selectedMethod) {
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

    /// The picker's name for `level`; the number for one it does not offer.
    static func title(ofLevel level: Int) -> String {
        levels.first { $0.0 == level }?.1 ?? "\(level)"
    }
}
