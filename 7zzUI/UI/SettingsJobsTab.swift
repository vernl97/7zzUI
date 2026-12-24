//
//  SettingsJobsTab.swift
//  7zzUI
//
//  How many jobs run at once, how many threads each may use, and the
//  priority they run with.
//

import SwiftUI

struct SettingsJobsTab: View {
    @Bindable var preferences: Preferences

    private static let queueFooter: LocalizedStringKey =
        "Waiting extractions and compressions take turns."

    private static let priorities: [JobPriority] = [.lowest, .low, .normal, .high, .highest]

    var body: some View {
        Form {
            Section {
                boundedPicker(
                    "Maximum simultaneous operations",
                    selection: $preferences.maxConcurrentOperations,
                    range: 1...Preferences.maxConcurrentOperationsLimit)
                boundedPicker(
                    "Maximum simultaneous extractions",
                    selection: $preferences.maxConcurrentExtractions,
                    range: 1...Preferences.maxConcurrentExtractionsLimit)
                boundedPicker(
                    "Maximum simultaneous compressions",
                    selection: $preferences.maxConcurrentCompressions,
                    range: 1...Preferences.maxConcurrentCompressionsLimit)
            } header: {
                Text("Concurrency")
            }

            Section {
                Toggle("Queue extractions separately", isOn: $preferences.separateExtractionQueue)
                    .accessibilityLabel(Text("Queue extractions separately"))
                    .accessibilityHint(Text(Self.queueFooter))
            } footer: {
                Text(Self.queueFooter)
            }

            Section {
                Picker("Threads per operation", selection: $preferences.maxThreadsPerOperation) {
                    Text("Automatic (\(ProcessInfo.processInfo.activeProcessorCount))").tag(Int?.none)
                    ForEach(1...Preferences.maxThreadsPerOperationLimit, id: \.self) { count in
                        Text("\(count)").tag(Int?.some(count))
                    }
                }
                .accessibilityLabel(Text("Threads per operation"))
                .accessibilityValue(threadsValue)
            } header: {
                Text("Threads")
            }

            Section {
                Picker("Task priority", selection: $preferences.jobPriority) {
                    ForEach(Self.priorities, id: \.self) { priority in
                        Text(priority.localizedTitle).tag(priority)
                    }
                }
                .accessibilityLabel(Text("Task priority"))
                .accessibilityValue(Text(preferences.jobPriority.localizedTitle))

                Toggle("Use lowest priority on battery", isOn: $preferences.useLowestPriorityOnBattery)
                    .accessibilityLabel(Text("Use lowest priority on battery"))
            } header: {
                Text("Priority")
            }
        }
        .formStyle(.grouped)
    }

    private func boundedPicker(
        _ title: LocalizedStringKey,
        selection: Binding<Int>,
        range: ClosedRange<Int>
    ) -> some View {
        Picker(title, selection: selection) {
            ForEach(range, id: \.self) { count in
                Text("\(count)").tag(count)
            }
        }
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text("\(selection.wrappedValue) operations"))
    }

    private var threadsValue: Text {
        if let count = preferences.maxThreadsPerOperation {
            return Text("\(count)")
        }
        return Text("Automatic (\(ProcessInfo.processInfo.activeProcessorCount))")
    }
}

extension JobPriority {
    fileprivate var localizedTitle: String {
        switch self {
        case .lowest: String(localized: "Lowest priority")
        case .low: String(localized: "Low priority")
        case .normal: String(localized: "Normal priority")
        case .high: String(localized: "High priority")
        case .highest: String(localized: "Highest priority")
        }
    }
}
