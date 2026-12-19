//
//  PreferencesTests.swift
//  7zzUITests
//
//  The bring-to-front preference and its persisted default.
//

import XCTest

@testable import _7zzUI

@MainActor
final class PreferencesTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "PreferencesTests-\(UUID().uuidString)"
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

    func testBringToFrontDefaultsToTrueWhenKeyIsMissing() {
        XCTAssertNil(defaults.persistentDomain(forName: suiteName)?["BringToFrontOnTaskStart"])
        let preferences = Preferences(defaults: defaults)
        XCTAssertTrue(preferences.bringToFrontOnTaskStart)
    }

    func testSettingFalsePersistsToTheExactKeyAndReloadsAsFalse() {
        let preferences = Preferences(defaults: defaults)
        preferences.bringToFrontOnTaskStart = false

        XCTAssertEqual(
            defaults.persistentDomain(forName: suiteName)?["BringToFrontOnTaskStart"] as? Bool,
            false)
        XCTAssertFalse(Preferences(defaults: defaults).bringToFrontOnTaskStart)
    }

    func testSettingTruePersistsToTheExactKeyAndReloadsAsTrue() {
        let preferences = Preferences(defaults: defaults)
        preferences.bringToFrontOnTaskStart = false
        preferences.bringToFrontOnTaskStart = true

        XCTAssertEqual(
            defaults.persistentDomain(forName: suiteName)?["BringToFrontOnTaskStart"] as? Bool,
            true)
        XCTAssertTrue(Preferences(defaults: defaults).bringToFrontOnTaskStart)
    }

    func testAlwaysExtractIntoSubfolderDefaultsToFalseWhenKeyIsMissing() {
        XCTAssertNil(defaults.persistentDomain(forName: suiteName)?["AlwaysExtractIntoSubfolder"])
        XCTAssertFalse(Preferences(defaults: defaults).alwaysExtractsIntoSubfolder)
    }

    func testAlwaysExtractIntoSubfolderPersistsToExactKeyAndReloads() {
        let preferences = Preferences(defaults: defaults)
        preferences.alwaysExtractsIntoSubfolder = true

        XCTAssertEqual(
            defaults.persistentDomain(forName: suiteName)?["AlwaysExtractIntoSubfolder"] as? Bool,
            true)
        XCTAssertTrue(Preferences(defaults: defaults).alwaysExtractsIntoSubfolder)

        preferences.alwaysExtractsIntoSubfolder = false

        XCTAssertEqual(
            defaults.persistentDomain(forName: suiteName)?["AlwaysExtractIntoSubfolder"] as? Bool,
            false)
        XCTAssertFalse(Preferences(defaults: defaults).alwaysExtractsIntoSubfolder)
    }

    func testInheritQuarantineDefaultsToTrueWhenKeyIsMissing() {
        XCTAssertNil(defaults.persistentDomain(forName: suiteName)?["InheritsQuarantineFromDownloads"])
        XCTAssertTrue(Preferences(defaults: defaults).inheritsQuarantineFromDownloads)
    }

    func testInheritQuarantinePersistsToExactKeyAndReloads() {
        let preferences = Preferences(defaults: defaults)
        preferences.inheritsQuarantineFromDownloads = false

        XCTAssertEqual(
            defaults.persistentDomain(forName: suiteName)?["InheritsQuarantineFromDownloads"] as? Bool,
            false)
        XCTAssertFalse(Preferences(defaults: defaults).inheritsQuarantineFromDownloads)

        preferences.inheritsQuarantineFromDownloads = true

        XCTAssertEqual(
            defaults.persistentDomain(forName: suiteName)?["InheritsQuarantineFromDownloads"] as? Bool,
            true)
        XCTAssertTrue(Preferences(defaults: defaults).inheritsQuarantineFromDownloads)
    }

    func testDetectArchiveContentDefaultsToTrueWhenKeyIsMissing() {
        XCTAssertNil(defaults.persistentDomain(forName: suiteName)?["DetectArchiveContent"])
        let preferences = Preferences(defaults: defaults)
        XCTAssertTrue(preferences.detectsArchiveContent)
    }

    func testDetectArchiveContentPersistsToExactKeyAndReloads() {
        let preferences = Preferences(defaults: defaults)
        preferences.detectsArchiveContent = false

        XCTAssertEqual(
            defaults.persistentDomain(forName: suiteName)?["DetectArchiveContent"] as? Bool,
            false)
        XCTAssertFalse(Preferences(defaults: defaults).detectsArchiveContent)

        preferences.detectsArchiveContent = true

        XCTAssertEqual(
            defaults.persistentDomain(forName: suiteName)?["DetectArchiveContent"] as? Bool,
            true)
        XCTAssertTrue(Preferences(defaults: defaults).detectsArchiveContent)
    }

    func testSchedulingDefaultsPreserveSequentialBehavior() {
        let preferences = Preferences(defaults: defaults)
        XCTAssertEqual(preferences.maxConcurrentOperations, 1)
        XCTAssertEqual(preferences.maxConcurrentExtractions, 1)
        XCTAssertEqual(preferences.maxConcurrentCompressions, 1)
        XCTAssertFalse(preferences.separateExtractionQueue)
        XCTAssertNil(preferences.maxThreadsPerOperation)
        XCTAssertEqual(preferences.jobPriority, .normal)
        XCTAssertFalse(preferences.useLowestPriorityOnBattery)
    }

    func testSchedulingPreferencesPersistToExactKeysAndReload() {
        let preferences = Preferences(defaults: defaults)
        preferences.maxConcurrentOperations = 3
        preferences.maxConcurrentExtractions = 2
        preferences.maxConcurrentCompressions = 4
        preferences.separateExtractionQueue = true
        preferences.maxThreadsPerOperation = 2
        preferences.jobPriority = .lowest
        preferences.useLowestPriorityOnBattery = true

        let domain = defaults.persistentDomain(forName: suiteName)
        XCTAssertEqual(domain?["MaxConcurrentOperations"] as? Int, 3)
        XCTAssertEqual(domain?["MaxConcurrentExtractions"] as? Int, 2)
        XCTAssertEqual(domain?["MaxConcurrentCompressions"] as? Int, 4)
        XCTAssertEqual(domain?["SeparateExtractionQueue"] as? Bool, true)
        XCTAssertEqual(domain?["MaxThreadsPerOperation"] as? Int, 2)
        XCTAssertEqual(domain?["JobPriority"] as? String, "lowest")
        XCTAssertEqual(domain?["UseLowestPriorityOnBattery"] as? Bool, true)

        let reloaded = Preferences(defaults: defaults)
        XCTAssertEqual(reloaded.maxConcurrentOperations, 3)
        XCTAssertEqual(reloaded.maxConcurrentExtractions, 2)
        XCTAssertEqual(reloaded.maxConcurrentCompressions, 4)
        XCTAssertTrue(reloaded.separateExtractionQueue)
        XCTAssertEqual(reloaded.maxThreadsPerOperation, 2)
        XCTAssertEqual(reloaded.jobPriority, .lowest)
        XCTAssertTrue(reloaded.useLowestPriorityOnBattery)
    }

    func testInvalidSchedulingPreferencesClampOnLoadAndReload() {
        defaults.set(0, forKey: "MaxConcurrentOperations")
        defaults.set(42, forKey: "MaxConcurrentCompressions")
        defaults.set(0, forKey: "MaxThreadsPerOperation")
        defaults.set("unknown", forKey: "JobPriority")

        let preferences = Preferences(defaults: defaults)
        XCTAssertEqual(preferences.maxConcurrentOperations, 1)
        XCTAssertEqual(preferences.maxConcurrentCompressions, 8)
        XCTAssertNil(preferences.maxThreadsPerOperation)
        XCTAssertEqual(preferences.jobPriority, .normal)

        let domain = defaults.persistentDomain(forName: suiteName)
        XCTAssertEqual(domain?["MaxConcurrentOperations"] as? Int, 1)
        XCTAssertEqual(domain?["MaxConcurrentCompressions"] as? Int, 8)
        XCTAssertNil(domain?["MaxThreadsPerOperation"])
        XCTAssertEqual(domain?["JobPriority"] as? String, "normal")

        let reloaded = Preferences(defaults: defaults)
        XCTAssertEqual(reloaded.maxConcurrentOperations, 1)
        XCTAssertEqual(reloaded.maxConcurrentCompressions, 8)
        XCTAssertNil(reloaded.maxThreadsPerOperation)
        XCTAssertEqual(reloaded.jobPriority, .normal)
    }
}
