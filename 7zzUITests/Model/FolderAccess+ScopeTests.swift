//
//  FolderAccess+ScopeTests.swift
//  7zzUITests
//
//  The sandbox races: shared prepares, forget winning over a resolve, and
//  balanced scopes when starting is cancelled.
//

import XCTest

@testable import _7zzUI

@MainActor
final class FolderAccessScopeTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "FolderAccessScopeTests-\(UUID().uuidString)"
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

    private func folder(_ name: String = "Docs") -> URL {
        URL(filePath: "/tmp/7zzUI-scope-\(name)", directoryHint: .isDirectory)
    }

    private func key(_ folder: URL) -> String {
        var path = folder.standardized.path(percentEncoded: false)
        if path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }

    private func seeded(_ folder: URL) {
        defaults.set([key(folder): Data([1, 2, 3])], forKey: "GrantedFolderBookmarks")
    }

    /// Two prepares for the same folder share one resolve and start the
    /// scope exactly once.
    func testTwoPreparesAtOnceShareOneResolveAndStart() async {
        let folder = folder()
        seeded(folder)
        let gate = BlockingGate()
        let resolves = Counter()
        let starts = Counter()
        let stops = Counter()
        let allowed = Flag()
        let operations = FolderAccessOperations(
            probe: { _ in allowed.value },
            resolve: { _ in
                resolves.increment()
                gate.enterAndWait()
                return (folder, false)
            },
            makeBookmark: { _ in nil },
            start: { _ in
                starts.increment()
                allowed.value = true
                return true
            },
            stop: { _ in stops.increment() })
        let access = FolderAccess(defaults: defaults, operations: operations)

        let first = Task { await access.prepare(folder) }
        await waitUntil { gate.entered == 1 }
        let second = Task { await access.prepare(folder) }
        await Task.yield()
        gate.open()
        let results = await (first.value, second.value)

        XCTAssertEqual(results.0, true)
        XCTAssertEqual(results.1, true)
        XCTAssertEqual(resolves.value, 1, "one resolve shared by both prepares")
        XCTAssertEqual(starts.value, 1, "one started scope per folder")
        XCTAssertEqual(stops.value, 0)
    }

    /// A forget during the resolve wins: no scope or bookmark comes back.
    func testForgetDuringAResolveWins() async {
        let folder = folder()
        seeded(folder)
        let gate = BlockingGate()
        let starts = Counter()
        let stops = Counter()
        let operations = FolderAccessOperations(
            probe: { _ in false },
            resolve: { _ in
                gate.enterAndWait()
                return (folder, false)
            },
            makeBookmark: { _ in nil },
            start: { _ in
                starts.increment()
                return true
            },
            stop: { _ in stops.increment() })
        let access = FolderAccess(defaults: defaults, operations: operations)

        let preparing = Task { await access.prepare(folder) }
        await waitUntil { gate.entered == 1 }
        access.forget(folder)
        gate.open()
        let result = await preparing.value

        XCTAssertFalse(result)
        XCTAssertEqual(starts.value, 0, "forget won before any scope was started")
        XCTAssertEqual(stops.value, 0)
        XCTAssertTrue(access.grantedFolders.isEmpty)
        let stored = defaults.dictionary(forKey: "GrantedFolderBookmarks") as? [String: Data] ?? [:]
        XCTAssertTrue(stored.isEmpty, "the forgotten bookmark did not come back")
    }

    /// A forget while a stale bookmark is being refreshed wins: the scope is
    /// released and the bookmark is not written again.
    func testForgetDuringABookmarkRefreshWins() async {
        let folder = folder()
        seeded(folder)
        let gate = BlockingGate()
        let starts = Counter()
        let stops = Counter()
        let operations = FolderAccessOperations(
            probe: { _ in false },
            resolve: { _ in (folder, true) },
            makeBookmark: { _ in
                gate.enterAndWait()
                return Data([9, 9, 9])
            },
            start: { _ in
                starts.increment()
                return true
            },
            stop: { _ in stops.increment() })
        let access = FolderAccess(defaults: defaults, operations: operations)

        let preparing = Task { await access.prepare(folder) }
        await waitUntil { gate.entered == 1 }
        access.forget(folder)
        gate.open()
        let result = await preparing.value

        XCTAssertFalse(result)
        XCTAssertEqual(starts.value, 1)
        await waitUntil { stops.value == 1 }
        XCTAssertEqual(stops.value, 1, "the scope forget could not see yet was still stopped")
        XCTAssertTrue(access.grantedFolders.isEmpty)
        let stored = defaults.dictionary(forKey: "GrantedFolderBookmarks") as? [String: Data] ?? [:]
        XCTAssertTrue(stored.isEmpty, "the refreshed bookmark did not come back")
    }

    /// Allowing one folder says nothing about another: its check goes on.
    func testAGrantElsewhereDoesNotCancelACheck() async {
        let folder = folder()
        let other = self.folder("Other")
        seeded(folder)
        let gate = BlockingGate()
        let allowed = Flag()
        let stops = Counter()
        let otherKey = key(other)
        let operations = FolderAccessOperations(
            probe: { $0 == otherKey || allowed.value },
            resolve: { _ in
                gate.enterAndWait()
                return (folder, false)
            },
            makeBookmark: { _ in Data([7]) },
            start: { _ in
                allowed.value = true
                return true
            },
            stop: { _ in stops.increment() })
        let access = FolderAccess(defaults: defaults, operations: operations)

        let preparing = Task { await access.prepare(folder) }
        await waitUntil { gate.entered == 1 }
        async let first = access.grant(other)
        async let second = access.grant(other)
        let grants = await [first, second]
        gate.open()

        let prepared = await preparing.value
        XCTAssertEqual(grants, [true, true], "two grants at once are both true")
        XCTAssertTrue(prepared)
        await waitUntil { stops.value == 1 }
        XCTAssertEqual(access.grantedFolders.count, 2)
    }

    /// Two folders inside one granted folder, checked at once: the one that
    /// cannot be written to must not close the scope the other relies on.
    func testAFailedCheckDoesNotCloseAScopeAnotherOneUses() async {
        let parent = folder()
        let good = parent.appending(component: "Good", directoryHint: .isDirectory)
        let locked = parent.appending(component: "Locked", directoryHint: .isDirectory)
        seeded(parent)
        let gate = BlockingGate()
        let isOpen = Flag()
        let stops = Counter()
        let goodKey = key(good)
        let operations = FolderAccessOperations(
            probe: { path in
                guard isOpen.value, path == goodKey else { return false }
                gate.enterAndWait()
                return true
            },
            resolve: { _ in (parent, false) },
            makeBookmark: { _ in nil },
            start: { _ in
                isOpen.value = true
                return true
            },
            stop: { _ in stops.increment() })
        let access = FolderAccess(defaults: defaults, operations: operations)

        let working = Task { await access.prepare(good) }
        await waitUntil { gate.entered == 1 }
        let failed = await access.prepare(locked)
        gate.open()
        let worked = await working.value

        XCTAssertFalse(failed)
        XCTAssertTrue(worked)
        XCTAssertEqual(stops.value, 0)
    }

    /// Forgotten while it was still being recorded: it stays forgotten.
    func testForgetDuringAGrantWins() async {
        let folder = folder()
        let gate = BlockingGate()
        let stops = Counter()
        let operations = FolderAccessOperations(
            probe: { _ in true },
            resolve: { _ in nil },
            makeBookmark: { _ in
                gate.enterAndWait()
                return Data([7])
            },
            start: { _ in true },
            stop: { _ in stops.increment() })
        let access = FolderAccess(defaults: defaults, operations: operations)

        let granting = Task { await access.grant(folder) }
        await waitUntil { gate.entered == 1 }
        access.forgetEverything()
        gate.open()
        let granted = await granting.value

        XCTAssertFalse(granted)
        await waitUntil { stops.value == 1 }
        XCTAssertTrue(access.grantedFolders.isEmpty)
    }

    /// Cancelling while security-scoped access is being started stops what
    /// was started and reports cancellation.
    func testCancelledStartStillStopsItsScope() async {
        let gate = BlockingGate()
        let starts = Counter()
        let stops = Counter()
        let scope = SecurityScope(
            start: { _ in
                starts.increment()
                gate.enterAndWait()
                return true
            },
            stop: { _ in stops.increment() })
        let url = folder()

        let work = Task {
            try await withSecurityScopedAccess(to: [url], scope: scope) {}
        }
        await waitUntil { gate.entered == 1 }
        work.cancel()
        gate.open()
        do {
            try await work.value
            XCTFail("cancellation should be reported")
        } catch is CancellationError {
            // expected
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        XCTAssertEqual(starts.value, 1)
        XCTAssertEqual(stops.value, 1, "start and stop stay balanced")
    }
}

private final class BlockingGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var enteredCount = 0
    private var isOpen = false

    var entered: Int {
        condition.lock()
        defer { condition.unlock() }
        return enteredCount
    }

    func enterAndWait() {
        condition.lock()
        enteredCount += 1
        condition.broadcast()
        while !isOpen { condition.wait() }
        condition.unlock()
    }

    func open() {
        condition.lock()
        isOpen = true
        condition.broadcast()
        condition.unlock()
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false

    var value: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            stored = newValue
            lock.unlock()
        }
    }
}

@MainActor
private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > deadline {
            XCTFail("condition timed out")
            return
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
}
