//
//  RecentArchives+BookmarkTests.swift
//  7zzUITests
//
//  Bookmark work follows the entry: a clear or a newer record drops the
//  answer, and a failed bookmark never replaces a working one.
//

import XCTest

@testable import _7zzUI

@MainActor
final class RecentArchivesBookmarkTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "RecentArchivesBookmarkTests-\(UUID().uuidString)"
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

    private func archive(_ name: String) -> URL {
        URL(filePath: "/tmp/7zzUI-recents/\(name)")
    }

    func testTheEntryAppearsAtOnceWhileItsBookmarkFollows() async {
        let url = archive("slow.7z")
        let gate = BookmarkGate()
        let client = RecentBookmarkClient(
            create: { _ in
                gate.enterAndWait()
                return Data([4, 5, 6])
            },
            resolve: { _ in nil },
            startAccess: { _ in false })
        let recents = RecentArchives(defaults: defaults, bookmarks: client)

        let task = recents.record(url)
        XCTAssertEqual(recents.entries.map(\.path), [url.path])
        XCTAssertNil(recents.entries.first?.bookmark)

        await waitUntil { gate.entered == 1 }
        gate.open()
        await task?.value
        XCTAssertEqual(recents.entries.first?.bookmark, Data([4, 5, 6]))
    }

    func testClearingWhileABookmarkIsInFlightDropsTheBookmark() async {
        let url = archive("cleared.7z")
        let gate = BookmarkGate()
        let client = RecentBookmarkClient(
            create: { _ in
                gate.enterAndWait()
                return Data([1])
            },
            resolve: { _ in nil },
            startAccess: { _ in false })
        let recents = RecentArchives(defaults: defaults, bookmarks: client)

        let task = recents.record(url)
        await waitUntil { gate.entered == 1 }
        recents.clear()
        gate.open()
        await task?.value

        XCTAssertTrue(recents.entries.isEmpty)
        let reopened = RecentArchives(defaults: defaults, bookmarks: client)
        XCTAssertTrue(reopened.entries.isEmpty)
    }

    func testAFailedBookmarkNeverReplacesAWorkingOne() async {
        let url = archive("kept.7z")
        let source = BookmarkSource([Data([1, 2]), nil])
        let client = RecentBookmarkClient(
            create: { _ in source.next() },
            resolve: { _ in nil },
            startAccess: { _ in false })
        let recents = RecentArchives(defaults: defaults, bookmarks: client)

        await recents.record(url)?.value
        XCTAssertEqual(recents.entries.first?.bookmark, Data([1, 2]))

        await recents.record(url)?.value
        XCTAssertEqual(recents.entries.count, 1)
        XCTAssertEqual(recents.entries.first?.bookmark, Data([1, 2]), "the working bookmark stays")
    }

    func testReplacingAnEntryWhileItsBookmarkIsInFlightDropsTheOldAnswer() async {
        let url = archive("replaced.7z")
        let gate = BookmarkGate()
        let source = BookmarkSource([Data([1]), Data([2])], blockingFirst: gate)
        let client = RecentBookmarkClient(
            create: { _ in source.next() },
            resolve: { _ in nil },
            startAccess: { _ in false })
        let recents = RecentArchives(defaults: defaults, bookmarks: client)

        let first = recents.record(url)
        await waitUntil { gate.entered == 1 }
        let second = recents.record(url)
        await second?.value
        XCTAssertEqual(recents.entries.first?.bookmark, Data([2]))

        gate.open()
        await first?.value
        XCTAssertEqual(recents.entries.first?.bookmark, Data([2]), "the older answer was dropped")
    }
}

private final class BookmarkGate: @unchecked Sendable {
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

private final class BookmarkSource: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Data?]
    private let blockingFirst: BookmarkGate?
    private var calls = 0

    init(_ values: [Data?], blockingFirst: BookmarkGate? = nil) {
        self.values = values
        self.blockingFirst = blockingFirst
    }

    func next() -> Data? {
        lock.lock()
        let index = calls
        calls += 1
        lock.unlock()
        if index == 0 { blockingFirst?.enterAndWait() }
        return index < values.count ? values[index] : nil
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
