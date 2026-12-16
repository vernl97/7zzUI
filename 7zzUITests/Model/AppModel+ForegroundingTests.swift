//
//  AppModel+ForegroundingTests.swift
//  7zzUITests
//
//  Which window the app asks for and raises when a task starts, without
//  activating the real app.
//

import XCTest

@testable import _7zzUI

@MainActor
final class AppModelForegroundingTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var model: AppModel!
    private var activations = 0

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "AppModelForegroundingTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let preferences = Preferences(defaults: defaults)
        preferences.revealWhenDone = false
        model = AppModel(preferences: preferences)
        model.hasOtherOpenWindows = { false }
        model.onRequestTerminate = {}
        activations = 0
        model.activateApplication = { [weak self] in self?.activations += 1 }
    }

    override func tearDown() async throws {
        model = nil
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
            UserDefaults.standard.removeSuite(named: suiteName)
        }
        defaults = nil
        suiteName = nil
        try await super.tearDown()
    }

    func testUntrackedJobWithNoVisibleWindowRequestsMainAndActivates() {
        let job = makeJob()
        XCTAssertFalse(model.progressJobIDs.contains(job.id))

        model.bringToFrontForTaskStart(job)

        XCTAssertEqual(model.pendingWindows, [.main])
        XCTAssertEqual(activations, 1)
    }

    func testProgressTrackedJobWithNoVisibleWindowRequestsProgressAndActivates() {
        let job = makeJob()
        model.progressJobIDs = [job.id]

        model.bringToFrontForTaskStart(job)

        XCTAssertEqual(model.pendingWindows, [.progress])
        XCTAssertEqual(activations, 1)
    }

    func testOpenMainWindowDoesNotAddRequestButStillActivates() {
        let job = makeJob()
        model.setMainWindowOpen(true)

        model.bringToFrontForTaskStart(job)

        XCTAssertTrue(model.pendingWindows.isEmpty)
        XCTAssertEqual(activations, 1)
    }

    func testExistingPendingRequestIsNotDuplicated() {
        let job = makeJob()
        model.show(.main)
        XCTAssertEqual(model.pendingWindows, [.main])

        model.bringToFrontForTaskStart(job)

        XCTAssertEqual(model.pendingWindows, [.main])
        XCTAssertEqual(activations, 1)
    }

    private func makeJob() -> Job {
        Job(.extract(archive: URL(filePath: "/nowhere/sample.7z")))
    }
}
