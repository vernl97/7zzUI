//
//  ArchiveBrowser+SweepTests.swift
//  7zzUITests
//
//  The launch sweep moves the old scratch root aside at once and deletes it
//  in the background, without ever touching a window opened after launch.
//

import XCTest

@testable import _7zzUI

@MainActor
final class ArchiveBrowserSweepTests: XCTestCase {
    func testTheSweepMovesTheOldRootAsideAndLeavesANewWindowAlone() async throws {
        let parent = URL(filePath: NSTemporaryDirectory()).appending(
            component: "7zzUI-sweep-\(UUID().uuidString)", directoryHint: .isDirectory)
        let root = parent.appending(component: "Browse", directoryHint: .isDirectory)
        let oldWindow = root.appending(component: "old-window", directoryHint: .isDirectory)
        let earlierSweep = parent.appending(
            component: "Browse.sweeping-earlier", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: oldWindow, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: earlierSweep, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }

        ArchiveBrowser.sweepAbandonedScratch(root: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path), "moved aside before returning")

        let newWindow = root.appending(component: "new-window", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: newWindow, withIntermediateDirectories: true)

        let deadline = Date().addingTimeInterval(5)
        while FileManager.default.fileExists(atPath: earlierSweep.path) {
            if Date() > deadline {
                XCTFail("earlier sweep leftover was not deleted")
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: earlierSweep.path))
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: newWindow.path),
            "a window opened after launch keeps its scratch folder")
    }
}
