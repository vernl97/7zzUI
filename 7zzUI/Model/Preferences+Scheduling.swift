//
//  Preferences+Scheduling.swift
//  7zzUI
//
//  Scheduling, concurrency and priority preferences.
//

import Foundation

/// How eagerly a job claims system resources.
nonisolated enum JobPriority: String, CaseIterable, Identifiable, Sendable {
    case lowest
    case low
    case normal
    case high
    case highest

    var id: String { rawValue }

    var qualityOfService: QualityOfService {
        switch self {
        case .lowest: .background
        case .low: .utility
        case .normal: .default
        case .high: .userInitiated
        case .highest: .userInteractive
        }
    }

    var taskPriority: TaskPriority {
        switch self {
        case .lowest: .background
        case .low: .low
        case .normal: .medium
        case .high: .high
        case .highest: .high
        }
    }
}

extension Preferences {
    nonisolated static let maxConcurrentOperationsLimit = 8
    nonisolated static let maxConcurrentExtractionsLimit = 8
    nonisolated static let maxConcurrentCompressionsLimit = 8

    nonisolated static var maxThreadsPerOperationLimit: Int {
        max(1, ProcessInfo.processInfo.activeProcessorCount)
    }

    /// The total as Settings changes it. The limits for extractions and
    /// compressions follow it down, and up too unless they were set lower:
    /// raising one while the total stayed at 1 used to do nothing.
    var simultaneousTasks: Int {
        get { maxConcurrentOperations }
        set {
            let old = maxConcurrentOperations
            maxConcurrentOperations = newValue
            let new = maxConcurrentOperations
            if maxConcurrentExtractions >= min(old, new) { maxConcurrentExtractions = new }
            if maxConcurrentCompressions >= min(old, new) { maxConcurrentCompressions = new }
        }
    }

    /// Clamps a concurrency limit to `1...limit`.
    nonisolated static func clampedConcurrencyLimit(_ value: Int, limit: Int) -> Int {
        min(max(value, 1), max(1, limit))
    }

    /// Clamps an explicit thread count to `1...maxThreadsPerOperationLimit`.
    nonisolated static func clampedThreadLimit(_ value: Int) -> Int {
        min(max(value, 1), maxThreadsPerOperationLimit)
    }

    /// Unknown stored priority names fall back to `.normal`.
    nonisolated static func validatedPriority(_ rawValue: String?) -> JobPriority {
        rawValue.flatMap(JobPriority.init(rawValue:)) ?? .normal
    }

    /// The priority a new job should run at right now.
    func effectivePriority(isOnBattery: Bool) -> JobPriority {
        if useLowestPriorityOnBattery && isOnBattery { return .lowest }
        return jobPriority
    }

    /// Clamps a concurrency limit, persists it, and returns the valid value.
    func clampLimit(_ value: Int, _ key: String, _ limit: Int) -> Int {
        let validated = Self.clampedConcurrencyLimit(value, limit: limit)
        defaults.set(validated, forKey: key)
        return validated
    }

    func clampOperations(_ value: Int) -> Int {
        clampLimit(value, "MaxConcurrentOperations", Self.maxConcurrentOperationsLimit)
    }

    func clampExtractions(_ value: Int) -> Int {
        clampLimit(value, "MaxConcurrentExtractions", Self.maxConcurrentExtractionsLimit)
    }

    func clampCompressions(_ value: Int) -> Int {
        clampLimit(value, "MaxConcurrentCompressions", Self.maxConcurrentCompressionsLimit)
    }

    /// Clamps or clears an explicit thread count and persists the result.
    func clampThreads(_ value: Int?) -> Int? {
        guard let value else {
            defaults.removeObject(forKey: "MaxThreadsPerOperation")
            return nil
        }
        let validated = Self.clampedThreadLimit(value)
        defaults.set(validated, forKey: "MaxThreadsPerOperation")
        return validated
    }

    /// Re-applies validation after `init` loads raw stored values, which does
    /// not trigger property observers.
    func validateSchedulingPreferences() {
        maxConcurrentOperations = maxConcurrentOperations
        maxConcurrentExtractions = maxConcurrentExtractions
        maxConcurrentCompressions = maxConcurrentCompressions
        separateExtractionQueue = separateExtractionQueue
        let threads = maxThreadsPerOperation
        maxThreadsPerOperation = threads == 0 ? nil : threads
        jobPriority = jobPriority
        useLowestPriorityOnBattery = useLowestPriorityOnBattery
    }
}
