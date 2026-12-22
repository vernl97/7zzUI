//
//  AppDelegateTests.swift
//  7zzUITests
//
//  A Quit from the Dock must not end a test run part way through.
//

import AppKit
import XCTest

@testable import _7zzUI

@MainActor
final class AppDelegateTests: XCTestCase {
    func testQuitIsRefusedWhileTestsRun() throws {
        let app = try XCTUnwrap(NSApp)
        XCTAssertEqual(AppDelegate().applicationShouldTerminate(app), .terminateCancel)
    }
}
