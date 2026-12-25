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

    private static let priorities: [JobPriority] = [.lowest, .low, .normal, .high, .highest]

    var body: some View {
        SettingsForm {
            countPicker(
                "Simultaneous tasks",
                selection: $preferences.simultaneousTasks,
                limit: Preferences.maxConcurrentOperationsLimit)
            // Never more than the total, and dimmed while tasks run singly:
            // a higher number here would do nothing.
            Group {
                countPicker(
                    "Extractions at most",
                    selection: capped($preferences.maxConcurrentExtractions),
                    limit: preferences.simultaneousTasks)
                countPicker(
                    "Compressions at most",
                    selection: capped($preferences.maxConcurrentCompressions),
                    limit: preferences.simultaneousTasks)
            }
            .disabled(preferences.simultaneousTasks == 1)
            Toggle(
                "Alternate between extractions and compressions",
                isOn: $preferences.separateExtractionQueue)

            SettingsGap()

            Picker(selection: $preferences.maxThreadsPerOperation) {
                Text("Automatic (\(ProcessInfo.processInfo.activeProcessorCount))").tag(Int?.none)
                ForEach(1...Preferences.maxThreadsPerOperationLimit, id: \.self) { count in
                    Text("\(count)").tag(Int?.some(count))
                }
            } label: {
                SettingsLabel("Threads per operation")
            }
            .accessibilityLabel(Text("Threads per operation"))
            .accessibilityValue(threadsValue)

            SettingsGap()

            Picker(selection: $preferences.jobPriority) {
                ForEach(Self.priorities, id: \.self) { priority in
                    Text(priority.localizedTitle).tag(priority)
                }
            } label: {
                SettingsLabel("Task priority")
            }
            .accessibilityLabel(Text("Task priority"))
            .accessibilityValue(Text(preferences.jobPriority.localizedTitle))
            Toggle("Use lowest priority on battery", isOn: $preferences.useLowestPriorityOnBattery)
        }
    }

    /// A limit saved above the total shows as the total, which is its effect.
    private func capped(_ limit: Binding<Int>) -> Binding<Int> {
        Binding {
            min(limit.wrappedValue, preferences.simultaneousTasks)
        } set: {
            limit.wrappedValue = $0
        }
    }

    private func countPicker(
        _ title: LocalizedStringKey, selection: Binding<Int>, limit: Int
    ) -> some View {
        Picker(selection: selection) {
            ForEach(1...limit, id: \.self) { count in
                Text("\(count)").tag(count)
            }
        } label: {
            SettingsLabel(title)
        }
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text("\(selection.wrappedValue)"))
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
