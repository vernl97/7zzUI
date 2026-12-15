//
//  PreferencesTests.swift
//  7zzUITests
//
//  The Dock icon preference: its default, persistence, and fallback for bad
//  stored values.
//

import XCTest

@testable import _7zzUI

@MainActor
final class PreferencesTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var preferences: Preferences!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "PreferencesTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        preferences = Preferences(defaults: defaults)
    }

    override func tearDown() async throws {
        preferences = nil
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
        suiteName = nil
        try await super.tearDown()
    }

    func testDefaultPolicyIsAlways() {
        XCTAssertEqual(preferences.dockIconPolicy, .always)
    }

    func testPolicyRoundTripsThroughUserDefaults() {
        for policy in DockIconPolicy.allCases {
            preferences.dockIconPolicy = policy
            XCTAssertEqual(defaults.string(forKey: "DockIconPolicy"), policy.rawValue)

            let reloaded = Preferences(defaults: defaults)
            XCTAssertEqual(reloaded.dockIconPolicy, policy)
        }
    }

    func testInvalidStoredValueFallsBackToAlways() {
        defaults.set("not-a-policy", forKey: "DockIconPolicy")

        let reloaded = Preferences(defaults: defaults)

        XCTAssertEqual(reloaded.dockIconPolicy, .always)
    }

    func testMissingStoredValueFallsBackToAlways() {
        defaults.removeObject(forKey: "DockIconPolicy")

        let reloaded = Preferences(defaults: defaults)

        XCTAssertEqual(reloaded.dockIconPolicy, .always)
    }

    func testPolicyRawValuesAndIdentity() {
        XCTAssertEqual(DockIconPolicy.always.rawValue, "always")
        XCTAssertEqual(DockIconPolicy.onlyIfConfigurationWindowsOpen.rawValue, "onlyIfConfigurationWindowsOpen")
        XCTAssertEqual(DockIconPolicy.never.rawValue, "never")
        for policy in DockIconPolicy.allCases {
            XCTAssertEqual(policy.id, policy.rawValue)
        }
    }
}
