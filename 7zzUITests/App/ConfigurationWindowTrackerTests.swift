//
//  ConfigurationWindowTrackerTests.swift
//  7zzUITests
//
//  Pure configuration-window classification, visibility counting, Dock
//  policy selection and hidden-Dock progress fallback.
//

import AppKit
import SevenZipCore
import XCTest

@testable import _7zzUI

@MainActor
final class ConfigurationWindowTrackerTests: XCTestCase {
    func testOnlyConfigurationWindowsAreClassified() {
        XCTAssertEqual(ConfigurationWindowKind.classify(identifier: "about"), .about)
        XCTAssertEqual(ConfigurationWindowKind.classify(identifier: "engine"), .engine)
        XCTAssertEqual(ConfigurationWindowKind.classify(identifier: "Settings"), .settings)
        for identifier in [
            WindowID.main, WindowID.progress, WindowID.browser, WindowID.checksums, "Extracting",
            "7zzUI", nil,
        ] as [String?] {
            XCTAssertNil(
                ConfigurationWindowKind.classify(identifier: identifier),
                "\(identifier ?? "nil") is not a configuration window")
        }
    }

    func testCountTracksOpenCloseAndOrderOutAcrossMultipleWindows() {
        var state = ConfigurationWindowState<Int>()
        XCTAssertEqual(state.visibleCount, 0)

        state.register(1, kind: .settings, isVisible: true)
        XCTAssertEqual(state.visibleCount, 1)

        state.register(2, kind: .about, isVisible: false)
        XCTAssertEqual(state.visibleCount, 1, "a registered but unshown window is not visible")

        state.setVisible(2, true)
        state.register(3, kind: .engine, isVisible: true)
        XCTAssertEqual(state.visibleCount, 3)

        // Ordering one out leaves the others counted.
        state.setVisible(1, false)
        XCTAssertEqual(state.visibleCount, 2)
        XCTAssertEqual(state.kind(of: 1), .settings)
        XCTAssertFalse(state.isVisible(1))

        // Closing one while another remains keeps the count above zero.
        state.remove(2)
        XCTAssertEqual(state.visibleCount, 1)

        // Closing or ordering out the last configuration window reaches zero.
        state.setVisible(3, false)
        XCTAssertEqual(state.visibleCount, 0)
        state.remove(3)
        XCTAssertEqual(state.visibleCount, 0)
        XCTAssertTrue(state.visibleWindows.isEmpty)
    }

    func testPolicySelectionForAllModesAsConfigurationWindowsOpenAndClose() {
        var state = ConfigurationWindowState<Int>()

        assertPolicies(configurationWindowCount: state.visibleCount)
        XCTAssertEqual(
            DockActivationController.policy(
                for: .whenConfigurationWindowsOpen, configurationWindowCount: state.visibleCount),
            .accessory)

        state.register(1, kind: .settings, isVisible: true)
        assertPolicies(configurationWindowCount: state.visibleCount)
        XCTAssertEqual(
            DockActivationController.policy(
                for: .whenConfigurationWindowsOpen, configurationWindowCount: state.visibleCount),
            .regular)

        state.register(2, kind: .engine, isVisible: true)
        assertPolicies(configurationWindowCount: state.visibleCount)
        XCTAssertEqual(
            DockActivationController.policy(
                for: .whenConfigurationWindowsOpen, configurationWindowCount: state.visibleCount),
            .regular)

        // Closing one of two leaves the Dock icon showing.
        state.remove(1)
        assertPolicies(configurationWindowCount: state.visibleCount)
        XCTAssertEqual(
            DockActivationController.policy(
                for: .whenConfigurationWindowsOpen, configurationWindowCount: state.visibleCount),
            .regular)

        // After the last one closes the icon disappears, using accessory.
        state.remove(2)
        assertPolicies(configurationWindowCount: state.visibleCount)
        XCTAssertEqual(
            DockActivationController.policy(
                for: .whenConfigurationWindowsOpen, configurationWindowCount: state.visibleCount),
            .accessory)
    }

    func testProgressWindowFallbackWhenDockIconIsHidden() {
        for mode in [DockVisibility.never, DockVisibility.whenConfigurationWindowsOpen] {
            XCTAssertTrue(
                DockProgressFallback.hidesDockIcon(for: mode, configurationWindowCount: 0))
            XCTAssertTrue(
                DockProgressFallback.shouldPresentProgressWindow(
                    explicit: nil, isMainWindowOpen: true, visibility: mode,
                    configurationWindowCount: 0),
                "hidden Dock must surface progress even with the main window open")
            XCTAssertTrue(
                DockProgressFallback.shouldPresentProgressWindow(
                    explicit: false, isMainWindowOpen: true, visibility: mode,
                    configurationWindowCount: 0),
                "a hidden Dock always needs the progress window")
        }

        XCTAssertTrue(
            DockProgressFallback.hidesDockIcon(
                for: .never, configurationWindowCount: 2))

        // A configuration window brings the Dock icon back, so the main
        // window's own progress surface is enough again.
        XCTAssertFalse(
            DockProgressFallback.hidesDockIcon(
                for: .whenConfigurationWindowsOpen, configurationWindowCount: 1))
        XCTAssertFalse(
            DockProgressFallback.shouldPresentProgressWindow(
                explicit: nil, isMainWindowOpen: true,
                visibility: .whenConfigurationWindowsOpen, configurationWindowCount: 1))

        // Always mode preserves existing behaviour: progress window only
        // when the main window is closed or explicitly requested.
        XCTAssertFalse(DockProgressFallback.hidesDockIcon(for: .always, configurationWindowCount: 0))
        XCTAssertFalse(
            DockProgressFallback.shouldPresentProgressWindow(
                explicit: nil, isMainWindowOpen: true, visibility: .always,
                configurationWindowCount: 0))
        XCTAssertTrue(
            DockProgressFallback.shouldPresentProgressWindow(
                explicit: nil, isMainWindowOpen: false, visibility: .always,
                configurationWindowCount: 0))
        XCTAssertTrue(
            DockProgressFallback.shouldPresentProgressWindow(
                explicit: true, isMainWindowOpen: true, visibility: .always,
                configurationWindowCount: 0))
        XCTAssertFalse(
            DockProgressFallback.shouldPresentProgressWindow(
                explicit: false, isMainWindowOpen: true, visibility: .always,
                configurationWindowCount: 0))
    }

    private func assertPolicies(
        configurationWindowCount: Int,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for mode in DockVisibility.allCases {
            let expected: NSApplication.ActivationPolicy
            switch mode {
            case .always:
                expected = .regular
            case .never:
                expected = .accessory
            case .whenConfigurationWindowsOpen:
                expected = configurationWindowCount > 0 ? .regular : .accessory
            }
            XCTAssertEqual(
                DockActivationController.policy(
                    for: mode, configurationWindowCount: configurationWindowCount),
                expected, "\(mode) with \(configurationWindowCount) configuration windows",
                file: file, line: line)
            XCTAssertNotEqual(
                DockActivationController.policy(
                    for: mode, configurationWindowCount: configurationWindowCount),
                .prohibited, "hidden Dock must still allow windows", file: file, line: line)
        }
    }
}
