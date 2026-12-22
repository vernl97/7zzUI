//
//  SettingsViewTests.swift
//  7zzUITests
//
//  Settings loads off the main actor, discards stale answers, keeps an
//  edited formats table, and shows a neutral state until the first load.
//

import XCTest

@testable import _7zzUI

@MainActor
final class SettingsViewTests: XCTestCase {
    func testAnOldRefreshArrivingLateDoesNotOverwriteANewerOne() async {
        let model = SettingsModel()
        let oldGate = AsyncGate()
        let old = snapshot(ours: ["old"])
        let new = snapshot(ours: ["new"])

        let older = Task {
            await model.refresh {
                await oldGate.enter()
                return old
            }
        }
        await oldGate.waitForEntry(1)
        await model.refresh { new }
        oldGate.open()
        await older.value

        XCTAssertEqual(Array(model.handlers.keys), ["new"])
        XCTAssertEqual(model.picked, ["new"])
        XCTAssertTrue(model.generalLoaded)
    }

    func testAnUntouchedTableFollowsAndAnEditedOneStays() async {
        let model = SettingsModel()
        await model.refresh { snapshot(ours: ["a"]) }
        XCTAssertEqual(model.picked, ["a"])

        await model.refresh { snapshot(ours: ["b"]) }
        XCTAssertEqual(model.handlers.keys.sorted(), ["b"])
        XCTAssertEqual(model.picked, ["b"], "untouched follows the system")

        model.picked = ["a"]
        await model.refresh { snapshot(ours: ["b", "c"]) }
        XCTAssertEqual(model.handlers.keys.sorted(), ["b", "c"])
        XCTAssertEqual(model.picked, ["a"], "edited stays")
    }

    func testNothingLooksLoadedBeforeTheFirstLoad() {
        let model = SettingsModel()
        XCTAssertFalse(model.generalLoaded)
        XCTAssertFalse(model.permissionsLoaded)
        XCTAssertTrue(model.handlers.isEmpty)
        XCTAssertTrue(model.folderChecks.isEmpty)
    }

    private func snapshot(ours: [String]) -> SettingsSnapshot {
        SettingsSnapshot(
            handlers: Dictionary(
                uniqueKeysWithValues: ours.map { ($0, SettingsGeneralTab.Handler(isOurs: true)) }),
            finderChecks: [],
            folderChecks: [],
            homeGranted: false)
    }
}

@MainActor
private final class AsyncGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var entered = 0

    func enter() async {
        entered += 1
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        let pending = waiters
        waiters = []
        pending.forEach { $0.resume() }
    }

    func waitForEntry(_ count: Int) async {
        let deadline = Date().addingTimeInterval(5)
        while entered < count {
            if Date() > deadline {
                XCTFail("refresh did not start")
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}
