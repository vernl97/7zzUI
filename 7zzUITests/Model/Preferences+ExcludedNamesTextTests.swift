//
//  Preferences+ExcludedNamesTextTests.swift
//  7zzUITests
//
//  The skipped names as the comma-separated text the Settings field edits.
//

import XCTest

@testable import _7zzUI

@MainActor
final class PreferencesExcludedNamesTextTests: XCTestCase {
    func testNamesRoundTripThroughTheFieldText() {
        let suiteName = "PreferencesExcludedNamesTextTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = Preferences(defaults: defaults)

        preferences.excludedNames = [".DS_Store", "Icon\r", "._*"]
        XCTAssertEqual(preferences.excludedNamesText, ".DS_Store, Icon\\r, ._*")

        preferences.excludedNamesText = "  a , b,, Icon\\r "
        XCTAssertEqual(preferences.excludedNames, ["a", "b", "Icon\r"])
    }
}
