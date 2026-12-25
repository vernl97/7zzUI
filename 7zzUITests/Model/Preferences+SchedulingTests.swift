//
//  Preferences+SchedulingTests.swift
//  7zzUITests
//
//  Scheduling, concurrency and priority preferences.
//

import XCTest

@testable import _7zzUI

@MainActor
final class PreferencesSchedulingTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "PreferencesSchedulingTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDown() async throws {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
            UserDefaults.standard.removeSuite(named: suiteName)
        }
        defaults = nil
        suiteName = nil
        try await super.tearDown()
    }

    private func persistedObject(_ key: String) -> Any? {
        defaults.persistentDomain(forName: suiteName)?[key]
    }

    // MARK: - Defaults

    func testSchedulingDefaultsWhenKeysAreMissing() {
        let keys = [
            "MaxConcurrentOperations", "MaxConcurrentExtractions", "MaxConcurrentCompressions",
            "SeparateExtractionQueue", "MaxThreadsPerOperation", "JobPriority",
            "UseLowestPriorityOnBattery",
        ]
        for key in keys {
            XCTAssertNil(persistedObject(key), "expected \(key) to be missing")
        }

        let preferences = Preferences(defaults: defaults)
        XCTAssertEqual(preferences.maxConcurrentOperations, 1)
        XCTAssertEqual(preferences.maxConcurrentExtractions, 1)
        XCTAssertEqual(preferences.maxConcurrentCompressions, 1)
        XCTAssertFalse(preferences.separateExtractionQueue)
        XCTAssertNil(preferences.maxThreadsPerOperation)
        XCTAssertEqual(preferences.jobPriority, .normal)
        XCTAssertFalse(preferences.useLowestPriorityOnBattery)
    }

    // MARK: - Persistence

    func testSchedulingPreferencesPersistToExactKeysAndReload() throws {
        let preferences = Preferences(defaults: defaults)
        preferences.maxConcurrentOperations = 4
        preferences.maxConcurrentExtractions = 3
        preferences.maxConcurrentCompressions = 2
        preferences.separateExtractionQueue = true
        preferences.maxThreadsPerOperation = 2
        preferences.jobPriority = .high
        preferences.useLowestPriorityOnBattery = true

        XCTAssertEqual(persistedObject("MaxConcurrentOperations") as? Int, 4)
        XCTAssertEqual(persistedObject("MaxConcurrentExtractions") as? Int, 3)
        XCTAssertEqual(persistedObject("MaxConcurrentCompressions") as? Int, 2)
        XCTAssertEqual(persistedObject("SeparateExtractionQueue") as? Bool, true)
        XCTAssertEqual(persistedObject("MaxThreadsPerOperation") as? Int, 2)
        XCTAssertEqual(persistedObject("JobPriority") as? String, "high")
        XCTAssertEqual(persistedObject("UseLowestPriorityOnBattery") as? Bool, true)

        let reloaded = Preferences(defaults: defaults)
        XCTAssertEqual(reloaded.maxConcurrentOperations, 4)
        XCTAssertEqual(reloaded.maxConcurrentExtractions, 3)
        XCTAssertEqual(reloaded.maxConcurrentCompressions, 2)
        XCTAssertTrue(reloaded.separateExtractionQueue)
        XCTAssertEqual(reloaded.maxThreadsPerOperation, 2)
        XCTAssertEqual(reloaded.jobPriority, .high)
        XCTAssertTrue(reloaded.useLowestPriorityOnBattery)
    }

    func testAutomaticThreadsRemovesKeyAndReloadsAsNil() {
        let preferences = Preferences(defaults: defaults)
        preferences.maxThreadsPerOperation = 3
        XCTAssertNotNil(persistedObject("MaxThreadsPerOperation"))

        preferences.maxThreadsPerOperation = nil
        XCTAssertNil(persistedObject("MaxThreadsPerOperation"))
        XCTAssertNil(Preferences(defaults: defaults).maxThreadsPerOperation)
    }

    func testStoredZeroThreadSentinelReloadsAsNil() {
        defaults.set(0, forKey: "MaxThreadsPerOperation")

        let preferences = Preferences(defaults: defaults)
        XCTAssertNil(preferences.maxThreadsPerOperation)
        XCTAssertNil(persistedObject("MaxThreadsPerOperation"))
        XCTAssertNil(Preferences(defaults: defaults).maxThreadsPerOperation)
    }

    // MARK: - The total and the limits under it

    func testRaisingTheTotalRaisesTheLimitsUnderIt() {
        let preferences = Preferences(defaults: defaults)

        preferences.simultaneousTasks = 4

        XCTAssertEqual(preferences.maxConcurrentOperations, 4)
        XCTAssertEqual(preferences.maxConcurrentExtractions, 4)
        XCTAssertEqual(preferences.maxConcurrentCompressions, 4)
    }

    func testALimitSetLowerStaysWhenTheTotalRises() {
        let preferences = Preferences(defaults: defaults)
        preferences.simultaneousTasks = 4
        preferences.maxConcurrentCompressions = 2

        preferences.simultaneousTasks = 6

        XCTAssertEqual(preferences.maxConcurrentExtractions, 6)
        XCTAssertEqual(preferences.maxConcurrentCompressions, 2)
    }

    func testLoweringTheTotalLowersTheLimitsUnderIt() {
        let preferences = Preferences(defaults: defaults)
        preferences.simultaneousTasks = 6
        preferences.maxConcurrentCompressions = 2

        preferences.simultaneousTasks = 3

        XCTAssertEqual(preferences.maxConcurrentExtractions, 3)
        XCTAssertEqual(preferences.maxConcurrentCompressions, 2)
    }

    // MARK: - Clamping and validation

    func testConcurrencyLimitsClampBelowAndAboveBoundsOnAssignment() {
        let preferences = Preferences(defaults: defaults)

        for value in [-10, 0, 1] {
            preferences.maxConcurrentOperations = value
            preferences.maxConcurrentExtractions = value
            preferences.maxConcurrentCompressions = value
            XCTAssertEqual(preferences.maxConcurrentOperations, 1)
            XCTAssertEqual(preferences.maxConcurrentExtractions, 1)
            XCTAssertEqual(preferences.maxConcurrentCompressions, 1)
            XCTAssertEqual(persistedObject("MaxConcurrentOperations") as? Int, 1)
            XCTAssertEqual(persistedObject("MaxConcurrentExtractions") as? Int, 1)
            XCTAssertEqual(persistedObject("MaxConcurrentCompressions") as? Int, 1)
        }

        for value in [9, 100] {
            preferences.maxConcurrentOperations = value
            preferences.maxConcurrentExtractions = value
            preferences.maxConcurrentCompressions = value
            XCTAssertEqual(preferences.maxConcurrentOperations, 8)
            XCTAssertEqual(preferences.maxConcurrentExtractions, 8)
            XCTAssertEqual(preferences.maxConcurrentCompressions, 8)
            XCTAssertEqual(persistedObject("MaxConcurrentOperations") as? Int, 8)
            XCTAssertEqual(persistedObject("MaxConcurrentExtractions") as? Int, 8)
            XCTAssertEqual(persistedObject("MaxConcurrentCompressions") as? Int, 8)
        }
    }

    func testThreadLimitClampsBelowAndAboveBoundsOnAssignment() {
        let preferences = Preferences(defaults: defaults)
        let limit = Preferences.maxThreadsPerOperationLimit
        XCTAssertGreaterThanOrEqual(limit, 1)

        preferences.maxThreadsPerOperation = -5
        XCTAssertEqual(preferences.maxThreadsPerOperation, 1)
        XCTAssertEqual(persistedObject("MaxThreadsPerOperation") as? Int, 1)

        preferences.maxThreadsPerOperation = 0
        XCTAssertEqual(preferences.maxThreadsPerOperation, 1)
        XCTAssertEqual(persistedObject("MaxThreadsPerOperation") as? Int, 1)

        preferences.maxThreadsPerOperation = limit + 1
        XCTAssertEqual(preferences.maxThreadsPerOperation, limit)
        XCTAssertEqual(persistedObject("MaxThreadsPerOperation") as? Int, limit)
        XCTAssertEqual(Preferences(defaults: defaults).maxThreadsPerOperation, limit)
    }

    func testInvalidPersistedValuesAreClampedAndWrittenBackOnInit() {
        defaults.set(-4, forKey: "MaxConcurrentOperations")
        defaults.set(0, forKey: "MaxConcurrentExtractions")
        defaults.set(99, forKey: "MaxConcurrentCompressions")
        defaults.set(limitPlusTen, forKey: "MaxThreadsPerOperation")
        defaults.set("urgent", forKey: "JobPriority")

        let preferences = Preferences(defaults: defaults)

        XCTAssertEqual(preferences.maxConcurrentOperations, 1)
        XCTAssertEqual(preferences.maxConcurrentExtractions, 1)
        XCTAssertEqual(preferences.maxConcurrentCompressions, 8)
        XCTAssertEqual(preferences.maxThreadsPerOperation, Preferences.maxThreadsPerOperationLimit)
        XCTAssertEqual(preferences.jobPriority, .normal)

        XCTAssertEqual(persistedObject("MaxConcurrentOperations") as? Int, 1)
        XCTAssertEqual(persistedObject("MaxConcurrentExtractions") as? Int, 1)
        XCTAssertEqual(persistedObject("MaxConcurrentCompressions") as? Int, 8)
        XCTAssertEqual(
            persistedObject("MaxThreadsPerOperation") as? Int,
            Preferences.maxThreadsPerOperationLimit)
        XCTAssertEqual(persistedObject("JobPriority") as? String, "normal")

        let reloaded = Preferences(defaults: defaults)
        XCTAssertEqual(reloaded.maxConcurrentOperations, 1)
        XCTAssertEqual(reloaded.maxConcurrentExtractions, 1)
        XCTAssertEqual(reloaded.maxConcurrentCompressions, 8)
        XCTAssertEqual(reloaded.maxThreadsPerOperation, Preferences.maxThreadsPerOperationLimit)
        XCTAssertEqual(reloaded.jobPriority, .normal)
    }

    func testNegativePersistedThreadCountClampsToOne() {
        defaults.set(-3, forKey: "MaxThreadsPerOperation")

        let preferences = Preferences(defaults: defaults)
        XCTAssertEqual(preferences.maxThreadsPerOperation, 1)
        XCTAssertEqual(persistedObject("MaxThreadsPerOperation") as? Int, 1)
    }

    func testInvalidPriorityRawValueFallsBackToNormal() {
        defaults.set("bogus", forKey: "JobPriority")

        let preferences = Preferences(defaults: defaults)
        XCTAssertEqual(preferences.jobPriority, .normal)
        XCTAssertEqual(persistedObject("JobPriority") as? String, "normal")
        XCTAssertEqual(Preferences(defaults: defaults).jobPriority, .normal)
    }

    // MARK: - Effective priority

    func testEffectivePriorityOnACReturnsConfiguredPriority() {
        let preferences = Preferences(defaults: defaults)
        preferences.jobPriority = .high
        preferences.useLowestPriorityOnBattery = true

        XCTAssertEqual(preferences.effectivePriority(isOnBattery: false), .high)
    }

    func testEffectivePriorityOnBatteryWithToggleOnReturnsLowest() {
        let preferences = Preferences(defaults: defaults)
        preferences.jobPriority = .high
        preferences.useLowestPriorityOnBattery = true

        XCTAssertEqual(preferences.effectivePriority(isOnBattery: true), .lowest)
    }

    func testEffectivePriorityOnBatteryWithToggleOffReturnsConfiguredPriority() {
        let preferences = Preferences(defaults: defaults)
        preferences.jobPriority = .highest
        preferences.useLowestPriorityOnBattery = false

        XCTAssertEqual(preferences.effectivePriority(isOnBattery: true), .highest)
    }

    // MARK: - Priority mappings

    func testPriorityIDsAndCases() {
        XCTAssertEqual(JobPriority.allCases, [.lowest, .low, .normal, .high, .highest])
        for priority in JobPriority.allCases {
            XCTAssertEqual(priority.id, priority.rawValue)
        }
    }

    func testQualityOfServiceMapping() {
        XCTAssertEqual(JobPriority.lowest.qualityOfService, .background)
        XCTAssertEqual(JobPriority.low.qualityOfService, .utility)
        XCTAssertEqual(JobPriority.normal.qualityOfService, .default)
        XCTAssertEqual(JobPriority.high.qualityOfService, .userInitiated)
        XCTAssertEqual(JobPriority.highest.qualityOfService, .userInteractive)
    }

    func testTaskPriorityMapping() {
        XCTAssertEqual(JobPriority.lowest.taskPriority, .background)
        XCTAssertEqual(JobPriority.low.taskPriority, .low)
        XCTAssertEqual(JobPriority.normal.taskPriority, .medium)
        XCTAssertEqual(JobPriority.high.taskPriority, .high)
        XCTAssertEqual(JobPriority.highest.taskPriority, .high)
    }

    private var limitPlusTen: Int { Preferences.maxThreadsPerOperationLimit + 10 }

    /// Every launch reads the preferences; only a value that was wrong is
    /// written back.
    func testReadingPreferencesWritesNothing() {
        _ = Preferences(defaults: defaults)
        XCTAssertNil(defaults.persistentDomain(forName: suiteName)?.keys.first)

        defaults.set(99, forKey: "MaxConcurrentExtractions")
        defaults.set("bogus", forKey: "JobPriority")
        _ = Preferences(defaults: defaults)
        XCTAssertEqual(
            defaults.persistentDomain(forName: suiteName)?.keys.sorted(), ["JobPriority", "MaxConcurrentExtractions"])
        XCTAssertEqual(
            persistedObject("MaxConcurrentExtractions") as? Int, Preferences.maxConcurrentExtractionsLimit)
        XCTAssertEqual(persistedObject("JobPriority") as? String, JobPriority.normal.rawValue)
    }
}
