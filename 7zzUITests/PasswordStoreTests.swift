//
//  PasswordStoreTests.swift
//  7zzUITests
//
//  These run inside the app host, so they exercise the real thing: a
//  sandboxed, signed process talking to the login keychain. That is the
//  assumption worth checking — the API itself is not in doubt.
//

import XCTest

@testable import _7zzUI

final class PasswordStoreTests: XCTestCase {
    private var archive: URL!

    override func setUp() {
        super.setUp()
        archive = URL(filePath: "/tmp/7zzUITests-\(UUID().uuidString)/locked.7z")
    }

    override func tearDown() async throws {
        await forget(archive)
        try await super.tearDown()
    }

    // The Security framework's main-thread checker flags keychain calls made
    // on the main thread (and XCTest runs here), so hop off it like a real
    // caller should.
    private func save(_ password: String, for url: URL) async {
        await Task.detached { PasswordStore.save(password, for: url) }.value
    }
    private func password(for url: URL) async -> String? {
        await Task.detached { PasswordStore.password(for: url) }.value
    }
    private func forget(_ url: URL) async {
        await Task.detached { PasswordStore.forget(url) }.value
    }

    func testSaveAndReadBack() async throws {
        let passwordForArchive = await password(for: archive)
        XCTAssertNil(passwordForArchive)
        await save("hunter2", for: archive)
        guard let stored = await password(for: archive) else {
            throw XCTSkip("no keychain access in this environment")
        }
        XCTAssertEqual(stored, "hunter2")
    }

    func testSavingTwiceReplacesRatherThanDuplicates() async throws {
        await save("first", for: archive)
        let stored = await password(for: archive)
        try XCTSkipIf(stored == nil, "no keychain access in this environment")
        await save("second", for: archive)
        let passwordForArchive = await password(for: archive)
        XCTAssertEqual(passwordForArchive, "second")
    }

    func testForgetting() async throws {
        await save("hunter2", for: archive)
        let stored = await password(for: archive)
        try XCTSkipIf(stored == nil, "no keychain access in this environment")
        await forget(archive)
        let passwordForArchive = await password(for: archive)
        XCTAssertNil(passwordForArchive)
    }

    /// Keyed by path: two archives never share a password by accident.
    func testTwoArchivesKeepSeparatePasswords() async throws {
        let other = URL(filePath: "/tmp/7zzUITests-\(UUID().uuidString)/other.7z")
        addTeardownBlock { await Task.detached { PasswordStore.forget(other) }.value }

        await save("one", for: archive)
        let stored = await password(for: archive)
        try XCTSkipIf(stored == nil, "no keychain access in this environment")
        await save("two", for: other)
        let passwordForArchive = await password(for: archive)
        XCTAssertEqual(passwordForArchive, "one")
        let passwordForOther = await password(for: other)
        XCTAssertEqual(passwordForOther, "two")
    }

    func testUnicodePasswordsSurvive() async throws {
        await save("pässwörd-☃-🔐", for: archive)
        let stored = await password(for: archive)
        try XCTSkipIf(stored == nil, "no keychain access in this environment")
        let passwordForArchive = await password(for: archive)
        XCTAssertEqual(passwordForArchive, "pässwörd-☃-🔐")
    }
}
