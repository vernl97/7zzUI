//
//  DockVisibilityTests.swift
//  7zzUITests
//
//  The Dock icon visibility preference: default, persistence, bad-value
//  fallback, and the pure show-Dock and activation-policy logic.
//

import SevenZipCore
import XCTest

@testable import _7zzUI

@MainActor
final class DockVisibilityTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "DockVisibilityTests-\(UUID().uuidString)"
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

    func testDefaultIsAlways() {
        let preferences = Preferences(defaults: defaults)

        XCTAssertEqual(preferences.dockVisibility, .always)
    }

    func testEachModeRoundTripsThroughAFreshPreferencesInstance() {
        for mode in DockVisibility.allCases {
            let preferences = Preferences(defaults: defaults)
            preferences.dockVisibility = mode

            XCTAssertEqual(defaults.string(forKey: "DockVisibility"), mode.rawValue)

            let reloaded = Preferences(defaults: defaults)
            XCTAssertEqual(reloaded.dockVisibility, mode)
        }
    }

    func testInvalidStoredValueFallsBackToAlways() {
        defaults.set("not-a-visibility", forKey: "DockVisibility")

        let preferences = Preferences(defaults: defaults)

        XCTAssertEqual(preferences.dockVisibility, .always)
    }

    func testShowsDockIconLogic() {
        XCTAssertTrue(DockVisibility.always.showsDockIcon(configurationWindowCount: 0))
        XCTAssertTrue(DockVisibility.always.showsDockIcon(configurationWindowCount: 3))
        XCTAssertFalse(DockVisibility.never.showsDockIcon(configurationWindowCount: 0))
        XCTAssertFalse(DockVisibility.never.showsDockIcon(configurationWindowCount: 3))
        XCTAssertFalse(
            DockVisibility.whenConfigurationWindowsOpen.showsDockIcon(configurationWindowCount: 0))
        XCTAssertTrue(
            DockVisibility.whenConfigurationWindowsOpen.showsDockIcon(configurationWindowCount: 1))
    }

    func testStaticPolicyMappingForAllModesAndCounts() {
        for count in [-1, 0, 1, 3] {
            XCTAssertEqual(
                DockActivationController.policy(for: .always, configurationWindowCount: count),
                .regular)
            XCTAssertEqual(
                DockActivationController.policy(for: .never, configurationWindowCount: count),
                .accessory)
            let expected: NSApplication.ActivationPolicy = count > 0 ? .regular : .accessory
            XCTAssertEqual(
                DockActivationController.policy(
                    for: .whenConfigurationWindowsOpen, configurationWindowCount: count),
                expected)
        }
        XCTAssertNotEqual(
            DockActivationController.policy(for: .never, configurationWindowCount: 1), .prohibited)
        XCTAssertNotEqual(
            DockActivationController.policy(
                for: .whenConfigurationWindowsOpen, configurationWindowCount: 0), .prohibited)
    }
}
