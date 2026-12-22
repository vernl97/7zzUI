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
        let gate = AsyncGate()
        let older = Task {
            await model.refreshHandlers {
                await gate.enter()
                return handlers(["old"])
            }
        }
        await gate.waitForEntry(1)
        await model.refreshHandlers { handlers(["new"]) }
        gate.open()
        await older.value

        XCTAssertEqual(Array(model.handlers.keys), ["new"])
        XCTAssertEqual(model.picked, ["new"])
    }

    func testAnUntouchedTableFollowsAndAnEditedOneStays() async {
        let model = SettingsModel()
        await model.refreshHandlers { handlers(["a"]) }
        XCTAssertEqual(model.picked, ["a"])

        await model.refreshHandlers { handlers(["b"]) }
        XCTAssertEqual(model.picked, ["b"], "untouched follows the system")

        model.picked = ["a"]
        await model.refreshHandlers { handlers(["b", "c"]) }
        XCTAssertEqual(model.handlers.keys.sorted(), ["b", "c"])
        XCTAssertEqual(model.picked, ["a"], "edited stays")
    }

    /// A folder on a server that does not answer must not hold up the
    /// formats, nor may Apply throw away the permission check on its way.
    func testTheTwoHalvesLoadApart() async {
        let model = SettingsModel()
        XCTAssertFalse(model.handlersLoaded)
        XCTAssertNil(model.permissions, "unknown, not empty, before the first check")

        let gate = AsyncGate()
        let slow = Task {
            await model.refreshPermissions {
                await gate.enter()
                return PermissionSnapshot(homeGranted: true)
            }
        }
        await gate.waitForEntry(1)
        await model.refreshHandlers { handlers(["a"]) }
        XCTAssertTrue(model.handlersLoaded)
        XCTAssertNil(model.permissions)

        model.setHandlers(handlers(["a", "b"]))
        gate.open()
        await slow.value
        XCTAssertEqual(model.picked, ["a", "b"])
        XCTAssertEqual(model.permissions?.homeGranted, true)
    }

    private func handlers(_ ours: [String]) -> [String: SettingsGeneralTab.Handler] {
        Dictionary(uniqueKeysWithValues: ours.map { ($0, .init(isOurs: true)) })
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
