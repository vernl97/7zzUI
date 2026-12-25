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

    /// Validates what `init` loaded raw. Only a value that has to change is
    /// written: this runs at every launch.
    func validateSchedulingPreferences() {
        validate(\.maxConcurrentOperations, limit: Self.maxConcurrentOperationsLimit)
        validate(\.maxConcurrentExtractions, limit: Self.maxConcurrentExtractionsLimit)
        validate(\.maxConcurrentCompressions, limit: Self.maxConcurrentCompressionsLimit)
        let threads = Self.validatedThreadLimit(maxThreadsPerOperation)
        if threads != maxThreadsPerOperation { maxThreadsPerOperation = threads }
        if defaults.string(forKey: "JobPriority") != jobPriority.rawValue { jobPriority = jobPriority }
    }

    private func validate(_ value: ReferenceWritableKeyPath<Preferences, Int>, limit: Int) {
        let validated = Self.clampedConcurrencyLimit(self[keyPath: value], limit: limit)
        if validated != self[keyPath: value] { self[keyPath: value] = validated }
    }

    /// A stored thread count as it applies: none at all, or 0, is no limit.
    nonisolated static func validatedThreadLimit(_ stored: Int?) -> Int? {
        guard let stored, stored != 0 else { return nil }
        return clampedThreadLimit(stored)
    }
}
