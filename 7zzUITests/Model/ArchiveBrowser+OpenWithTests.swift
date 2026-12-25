//
//  ArchiveBrowser+OpenWithTests.swift
//  7zzUITests
//
//  The applications offered for an extension are asked for once.
//

import XCTest

@testable import _7zzUI

@MainActor
final class ArchiveBrowserOpenWithTests: XCTestCase {
    func testApplicationsAreRememberedPerExtensionUntilForgotten() {
        OpenWithApplications.forget()
        XCTAssertTrue(OpenWithApplications.forExtension("").isEmpty)
        XCTAssertTrue(OpenWithApplications.cache.isEmpty)

        let applications = OpenWithApplications.forExtension("txt")
        XCTAssertFalse(applications.isEmpty, "TextEdit at least")
        XCTAssertLessThanOrEqual(applications.count, OpenWithApplications.applicationLimit)
        XCTAssertEqual(Set(applications).count, applications.count)
        XCTAssertEqual(OpenWithApplications.cache["txt"], applications)

        OpenWithApplications.forget()
        XCTAssertTrue(OpenWithApplications.cache.isEmpty)
    }

    func testTheCacheIsBounded() {
        OpenWithApplications.forget()
        defer { OpenWithApplications.forget() }
        for number in 0..<OpenWithApplications.extensionLimit + 10 {
            _ = OpenWithApplications.forExtension("made\(number)up")
            XCTAssertLessThanOrEqual(OpenWithApplications.cache.count, OpenWithApplications.extensionLimit)
        }
    }
}
