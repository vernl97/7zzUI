//
//  PowerSourceMonitorTests.swift
//  7zzUITests
//
//  Power-source monitoring with an injected provider.
//

import XCTest

@testable import _7zzUI

@MainActor
final class PowerSourceMonitorTests: XCTestCase {
    func testInitReadsInitialProviderValueOnBattery() {
        let monitor = PowerSourceMonitor(isOnBattery: { true }, observesSystem: false)
        XCTAssertTrue(monitor.isOnBattery)
    }

    func testInitReadsInitialProviderValueOnAC() {
        let monitor = PowerSourceMonitor(isOnBattery: { false }, observesSystem: false)
        XCTAssertFalse(monitor.isOnBattery)
    }

    func testRefreshUpdatesValueAndCallsOnChangeWhenItChanges() {
        var state = false
        let monitor = PowerSourceMonitor(isOnBattery: { state }, observesSystem: false)
        var changes = 0
        monitor.onChange = { changes += 1 }

        state = true
        monitor.refresh()
        XCTAssertTrue(monitor.isOnBattery)
        XCTAssertEqual(changes, 1)

        state = false
        monitor.refresh()
        XCTAssertFalse(monitor.isOnBattery)
        XCTAssertEqual(changes, 2)
    }

    func testRefreshDoesNotCallOnChangeWhenValueIsUnchanged() {
        let state = true
        let monitor = PowerSourceMonitor(isOnBattery: { state }, observesSystem: false)
        var changes = 0
        monitor.onChange = { changes += 1 }

        monitor.refresh()
        monitor.refresh()
        XCTAssertTrue(monitor.isOnBattery)
        XCTAssertEqual(changes, 0)
    }

    func testStartRefreshesInjectedProviderWithoutSystemObserver() {
        var state = false
        let monitor = PowerSourceMonitor(isOnBattery: { state }, observesSystem: false)
        var changes = 0
        monitor.onChange = { changes += 1 }

        state = true
        monitor.start()
        XCTAssertTrue(monitor.isOnBattery)
        XCTAssertEqual(changes, 1)

        // Calling start again is harmless and does not report a change.
        monitor.start()
        XCTAssertEqual(changes, 1)
    }

    func testOnChangeCanBeReplaced() {
        var state = false
        let monitor = PowerSourceMonitor(isOnBattery: { state }, observesSystem: false)
        var first = 0
        var second = 0
        monitor.onChange = { first += 1 }
        state = true
        monitor.refresh()

        monitor.onChange = { second += 1 }
        state = false
        monitor.refresh()

        XCTAssertEqual(first, 1)
        XCTAssertEqual(second, 1)
    }

    func testStopRemovesSystemObserverAndStartReinstallsInCommonModes() {
        let monitor = PowerSourceMonitor(isOnBattery: { false }, observesSystem: true)
        XCTAssertFalse(monitor.isObservingSystem)
        monitor.start()
        XCTAssertTrue(monitor.isObservingSystem)
        monitor.stop()
        XCTAssertFalse(monitor.isObservingSystem)
        // Idempotent stop and a later restart.
        monitor.stop()
        monitor.start()
        XCTAssertTrue(monitor.isObservingSystem)
        monitor.stop()
        XCTAssertFalse(monitor.isObservingSystem)
    }

    func testDeinitRemovesSystemObserverSafelyOnMainActor() {
        weak var weakMonitor: PowerSourceMonitor?
        do {
            let monitor = PowerSourceMonitor(isOnBattery: { false }, observesSystem: true)
            weakMonitor = monitor
            monitor.start()
            XCTAssertTrue(monitor.isObservingSystem)
        }
        XCTAssertNil(weakMonitor)
    }

    /// IOKit is asked off the main actor; the answer arrives later and agrees.
    func testTheSystemsStateArrivesAfterStarting() async throws {
        let monitor = PowerSourceMonitor(observesSystem: false)
        XCTAssertFalse(monitor.isOnBattery, "plugged in until known")
        monitor.start()
        let deadline = Date().addingTimeInterval(5)
        while monitor.isOnBattery != PowerSourceMonitor.currentIsOnBattery(), Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(monitor.isOnBattery, PowerSourceMonitor.currentIsOnBattery())
    }
}
