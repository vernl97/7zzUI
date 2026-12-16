//
//  AppModel+InteractionTests.swift
//  7zzUITests
//
//  Concurrent password prompts are serialized per window so answering or
//  cancelling one never strands another job's continuation.
//

import XCTest

@testable import _7zzUI

@MainActor
final class AppModelInteractionTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var model: AppModel!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "AppModelInteractionTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let preferences = Preferences(defaults: defaults)
        preferences.revealWhenDone = false
        preferences.offersKeychain = false
        model = AppModel(preferences: preferences)
        model.isProgressWindowOpen = true
    }

    override func tearDown() async throws {
        model?.queue.cancelAll()
        model = nil
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
            UserDefaults.standard.removeSuite(named: suiteName)
        }
        defaults = nil
        suiteName = nil
        try await super.tearDown()
    }

    func testConcurrentPromptsSerializeAndAnsweringOneShowsTheNext() async throws {
        let firstURL = URL(fileURLWithPath: "/tmp/first.7z")
        let secondURL = URL(fileURLWithPath: "/tmp/second.7z")
        let firstTask = Task {
            await self.model.askPassword(for: firstURL, incorrect: false, offersKeychain: false)
        }
        try await waitUntil { self.model.progressPasswordPrompt != nil }
        let firstPrompt = try XCTUnwrap(model.progressPasswordPrompt)
        XCTAssertEqual(firstPrompt.archiveName, "first.7z")

        let secondTask = Task {
            await self.model.askPassword(for: secondURL, incorrect: false, offersKeychain: false)
        }
        try await waitUntil { self.model.queuedProgressPasswordPrompts.count == 1 }
        XCTAssertEqual(model.progressPasswordPrompt?.id, firstPrompt.id)
        XCTAssertEqual(model.queuedProgressPasswordPrompts.map(\.archiveName), ["second.7z"])

        firstPrompt.password = "first-password"
        firstPrompt.submit()
        let firstAnswer = await firstTask.value
        XCTAssertEqual(firstAnswer?.password, "first-password")

        try await waitUntil { self.model.progressPasswordPrompt?.archiveName == "second.7z" }
        let secondPrompt = try XCTUnwrap(model.progressPasswordPrompt)
        XCTAssertNotEqual(secondPrompt.id, firstPrompt.id)
        XCTAssertTrue(model.queuedProgressPasswordPrompts.isEmpty)
        secondPrompt.cancel()
        let secondAnswer = await secondTask.value
        XCTAssertNil(secondAnswer)
        try await waitUntil { self.model.progressPasswordPrompt == nil }
    }

    func testCancellingAQueuedPromptDoesNotDisturbTheVisibleOne() async throws {
        let firstTask = Task {
            await self.model.askPassword(
                for: URL(fileURLWithPath: "/tmp/visible.7z"),
                incorrect: false, offersKeychain: false)
        }
        try await waitUntil { self.model.progressPasswordPrompt != nil }
        let firstPrompt = try XCTUnwrap(model.progressPasswordPrompt)

        let queuedTask = Task {
            await self.model.askPassword(
                for: URL(fileURLWithPath: "/tmp/queued.7z"),
                incorrect: false, offersKeychain: false)
        }
        try await waitUntil { self.model.queuedProgressPasswordPrompts.count == 1 }
        queuedTask.cancel()
        try await waitUntil { self.model.queuedProgressPasswordPrompts.isEmpty }
        let queuedAnswer = await queuedTask.value
        XCTAssertNil(queuedAnswer)
        XCTAssertEqual(model.progressPasswordPrompt?.id, firstPrompt.id)

        firstPrompt.password = "still-works"
        firstPrompt.submit()
        let firstAnswer = await firstTask.value
        XCTAssertEqual(firstAnswer?.password, "still-works")
        try await waitUntil { self.model.progressPasswordPrompt == nil }
    }

    private func waitUntil(
        timeout: TimeInterval = 5,
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("timed out waiting for condition")
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}
