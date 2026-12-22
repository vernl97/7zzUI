//
//  CompressPanelTests.swift
//  7zzUITests
//
//  The compress panel notices its browser toggling from the panel's resize
//  notification, not by polling.
//

import XCTest

@testable import _7zzUI

@MainActor
final class CompressPanelTests: XCTestCase {
    func testResizeNotificationDrivesTheExpansionCheck() {
        let panel = NSSavePanel()
        var changes = 0
        let token = CompressPanel.observeResize(of: panel) { changes += 1 }
        defer { NotificationCenter.default.removeObserver(token) }

        NotificationCenter.default.post(
            name: NSWindow.didResizeNotification, object: panel)
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        XCTAssertEqual(changes, 1)

        NotificationCenter.default.post(
            name: NSWindow.didResizeNotification, object: NSWindow())
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        XCTAssertEqual(changes, 1, "another panel's resize is ignored")
    }
}
