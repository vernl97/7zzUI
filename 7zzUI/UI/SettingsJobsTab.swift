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

    private static let concurrencyFooter: LocalizedStringKey =
        "These limits cap how many jobs may run at once. The overall maximum covers every kind of job; extractions and compressions also have their own caps."
    private static let queueFooter: LocalizedStringKey =
        "When on, extraction jobs wait in their own queue and are scheduled independently from compression jobs. Both queues make progress fairly, and extractions can still run alongside compressions when the overall, extraction, and compression limits allow. Extractions still count toward the overall maximum."
    private static let threadsFooter: LocalizedStringKey =
        "Automatic lets each operation use every active processor. Choosing a number caps threads per operation; some formats may ignore the cap."
    private static let priorityFooter: LocalizedStringKey =
        "Task priority maps to a Foundation Quality of Service class: Lowest is Background, Low is Utility, Normal is Default, High is User Initiated and Highest is User Interactive. Lower priorities yield CPU and I/O to more important work."
    private static let batteryFooter: LocalizedStringKey =
        "While on battery power, jobs use the lowest priority (Background), overriding the configured task priority. Your configured priority returns on AC power."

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
            } footer: {
                Text(Self.concurrencyFooter)
            }

            Section {
                Toggle("Queue extractions separately", isOn: $preferences.separateExtractionQueue)
                    .accessibilityLabel(Text("Queue extractions separately"))
                    .accessibilityHint(Text(Self.queueFooter))
                    .help(Text(Self.queueFooter))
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
                .accessibilityHint(Text(Self.threadsFooter))
                .help(Text(Self.threadsFooter))
            } header: {
                Text("Threads")
            } footer: {
                Text(Self.threadsFooter)
            }

            Section {
                Picker("Task priority", selection: $preferences.jobPriority) {
                    ForEach(Self.priorities, id: \.self) { priority in
                        Text(priority.localizedTitle).tag(priority)
                    }
                }
                .accessibilityLabel(Text("Task priority"))
                .accessibilityValue(Text(preferences.jobPriority.localizedTitle))
                .accessibilityHint(Text(Self.priorityFooter))
                .help(Text(Self.priorityFooter))

                Toggle("Use lowest priority on battery", isOn: $preferences.useLowestPriorityOnBattery)
                    .accessibilityLabel(Text("Use lowest priority on battery"))
                    .accessibilityHint(Text(Self.batteryFooter))
                    .help(Text(Self.batteryFooter))
            } header: {
                Text("Priority")
            } footer: {
                Text(Self.priorityFooter)
                Text(Self.batteryFooter)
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
        .accessibilityHint(Text(Self.concurrencyFooter))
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
