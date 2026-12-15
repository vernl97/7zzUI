//
//  DockIconControllerTests.swift
//  7zzUITests
//
//  The Dock icon policy, its activation policy, and the configuration
//  windows that can keep the icon visible.
//

import AppKit
import XCTest

@testable import _7zzUI

@MainActor
private final class PolicySpy {
    private(set) var applied: [NSApplication.ActivationPolicy] = []

    var last: NSApplication.ActivationPolicy? { applied.last }

    func apply(_ policy: NSApplication.ActivationPolicy) {
        applied.append(policy)
    }
}

@MainActor
final class DockIconControllerTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var preferences: Preferences!
    private var spy: PolicySpy!
    private var controller: DockIconController!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "DockIconControllerTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        preferences = Preferences(defaults: defaults)
        spy = PolicySpy()
        let controller = DockIconController(
            preferences: preferences,
            applyPolicy: { [weak spy] in spy?.apply($0) })
        self.controller = controller
        preferences.onDockIconPolicyChange = { [weak controller] in controller?.reevaluate() }
    }

    override func tearDown() async throws {
        preferences?.onDockIconPolicyChange = nil
        controller = nil
        spy = nil
        preferences = nil
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
        suiteName = nil
        try await super.tearDown()
    }

    func testAlwaysPolicyShowsDockWithAndWithoutConfigurationWindows() {
        controller.activate()
        XCTAssertEqual(spy.last, .regular)

        let token = controller.configurationWindowDidOpen()
        XCTAssertEqual(spy.last, .regular)

        controller.configurationWindowDidClose(token)
        XCTAssertEqual(spy.last, .regular)
    }

    func testNeverPolicyHidesDockEvenWithConfigurationWindowsOpen() {
        controller.activate()
        preferences.dockIconPolicy = .never
        XCTAssertEqual(spy.last, .accessory)

        let first = controller.configurationWindowDidOpen()
        let second = controller.configurationWindowDidOpen()
        XCTAssertEqual(spy.last, .accessory)

        controller.configurationWindowDidClose(first)
        XCTAssertEqual(spy.last, .accessory)
        controller.configurationWindowDidClose(second)
        XCTAssertEqual(spy.last, .accessory)
    }

    func testOnlyIfOpenPolicyNeedsAConfigurationWindow() {
        controller.activate()
        preferences.dockIconPolicy = .onlyIfConfigurationWindowsOpen
        XCTAssertEqual(spy.last, .accessory)

        let token = controller.configurationWindowDidOpen()
        XCTAssertEqual(spy.last, .regular)

        controller.configurationWindowDidClose(token)
        XCTAssertEqual(spy.last, .accessory)
    }

    func testMultipleConfigurationWindowTransitions() {
        controller.activate()
        preferences.dockIconPolicy = .onlyIfConfigurationWindowsOpen
        XCTAssertEqual(spy.last, .accessory)

        let first = controller.configurationWindowDidOpen()
        XCTAssertEqual(spy.last, .regular)

        let second = controller.configurationWindowDidOpen()
        XCTAssertEqual(spy.last, .regular)

        controller.configurationWindowDidClose(first)
        XCTAssertEqual(spy.last, .regular)

        controller.configurationWindowDidClose(second)
        XCTAssertEqual(spy.last, .accessory)
    }

    func testPreferenceChangeReappliesImmediatelyWithWindowOpen() {
        controller.activate()
        let token = controller.configurationWindowDidOpen()
        XCTAssertEqual(spy.last, .regular, "the default always policy keeps the icon visible")

        preferences.dockIconPolicy = .never
        XCTAssertEqual(spy.last, .accessory)

        preferences.dockIconPolicy = .onlyIfConfigurationWindowsOpen
        XCTAssertEqual(spy.last, .regular, "a configuration window is already open")

        preferences.dockIconPolicy = .never
        XCTAssertEqual(spy.last, .accessory)

        controller.configurationWindowDidClose(token)
        XCTAssertEqual(spy.last, .accessory)
    }

    func testLaunchAppliesStoredPolicy() {
        defaults.set(DockIconPolicy.never.rawValue, forKey: "DockIconPolicy")
        let storedPreferences = Preferences(defaults: defaults)
        let launchSpy = PolicySpy()
        let launchController = DockIconController(
            preferences: storedPreferences,
            applyPolicy: { [weak launchSpy] in launchSpy?.apply($0) })

        launchController.activate()

        XCTAssertEqual(launchSpy.applied, [.accessory])
    }

    func testLaunchAppliesStoredConditionalPolicyWithNoWindows() {
        defaults.set(DockIconPolicy.onlyIfConfigurationWindowsOpen.rawValue, forKey: "DockIconPolicy")
        let storedPreferences = Preferences(defaults: defaults)
        let launchSpy = PolicySpy()
        let launchController = DockIconController(
            preferences: storedPreferences,
            applyPolicy: { [weak launchSpy] in launchSpy?.apply($0) })

        launchController.activate()

        XCTAssertEqual(launchSpy.applied, [.accessory])
    }
}
