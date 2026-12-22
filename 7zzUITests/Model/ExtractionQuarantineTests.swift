//
//  ExtractionQuarantineTests.swift
//  7zzUITests
//
//  Deciding which files an extraction wrote should inherit quarantine.
//

import SevenZipCore
import XCTest

@testable import _7zzUI

final class ExtractionQuarantineTests: XCTestCase {
    private var root: URL!
    private var value: Quarantine.Properties!
    private let event = "11111111-2222-3333-4444-555555555555"

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ExtractionQuarantineTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let template = root.appendingPathComponent("template.zip")
        try Data("archive".utf8).write(to: template)
        var values = URLResourceValues()
        values.quarantineProperties = [
            "LSQuarantineAgentName": "Safari",
            "LSQuarantineAgentBundleIdentifier": "com.apple.Safari",
            "LSQuarantineType": "LSQuarantineTypeWebDownload",
            "LSQuarantineTimeStamp": Date(timeIntervalSince1970: 1_700_000_000),
            "LSQuarantineEventIdentifier": event,
        ]
        var copy = template
        try copy.setResourceValues(values)
        value = try XCTUnwrap(Quarantine.properties(of: template))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        root = nil
        value = nil
    }

    func testWholeStampsTheResultTree() async throws {
        let result = root.appendingPathComponent("result")
        try FileManager.default.createDirectory(at: result, withIntermediateDirectories: true)
        let file = result.appendingPathComponent("hello.txt")
        try Data("hello".utf8).write(to: file)

        await ExtractionQuarantine.whole(value, at: result).apply()

        XCTAssertEqual(eventIdentifier(of: result), event)
        XCTAssertEqual(eventIdentifier(of: file), event)
    }

    func testSelectionStampsANewEntry() async throws {
        let destination = root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let plan = ExtractionQuarantine.selection(
            value, destination: destination, relativePaths: ["hello.txt"], policy: .autoRename)
        let file = destination.appendingPathComponent("hello.txt")
        try Data("hello".utf8).write(to: file)

        await plan.apply()

        XCTAssertEqual(eventIdentifier(of: file), event)
    }

    func testSelectionSkipLeavesAnUntouchedExistingFileAlone() async throws {
        let destination = root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let existing = destination.appendingPathComponent("existing.txt")
        try Data("mine".utf8).write(to: existing)
        let existingBefore = Quarantine.properties(of: existing)
        let plan = ExtractionQuarantine.selection(
            value, destination: destination, relativePaths: ["existing.txt", "new.txt"], policy: .skip)
        let new = destination.appendingPathComponent("new.txt")
        try Data("new".utf8).write(to: new)

        await plan.apply()

        XCTAssertEqual(Quarantine.properties(of: existing), existingBefore)
        XCTAssertEqual(eventIdentifier(of: new), event)
    }

    func testSelectionOverwriteStampsReplacedFilesAndLeavesNeighbours() async throws {
        let destination = root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let replaced = destination.appendingPathComponent("hello.txt")
        let neighbour = destination.appendingPathComponent("neighbour.txt")
        try Data("old".utf8).write(to: replaced)
        try Data("mine".utf8).write(to: neighbour)
        let neighbourBefore = Quarantine.properties(of: neighbour)
        let plan = ExtractionQuarantine.selection(
            value, destination: destination, relativePaths: ["hello.txt"], policy: .overwrite)
        try Data("new".utf8).write(to: replaced)

        await plan.apply()

        XCTAssertEqual(eventIdentifier(of: replaced), event)
        XCTAssertEqual(Quarantine.properties(of: neighbour), neighbourBefore)
    }

    func testIncompleteOverwriteStampsOnlyWhatItReplaced() async throws {
        let destination = root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let replaced = destination.appendingPathComponent("replaced.txt")
        let unreached = destination.appendingPathComponent("unreached.txt")
        try Data("old".utf8).write(to: replaced)
        try Data("mine".utf8).write(to: unreached)
        let unreachedBefore = Quarantine.properties(of: unreached)
        let plan = ExtractionQuarantine.selection(
            value, destination: destination, relativePaths: ["replaced.txt", "unreached.txt"],
            policy: .overwrite)

        do {
            try await ExtractionQuarantine.stamping(plan) {
                try Data("incoming".utf8).write(to: replaced)
                throw CancellationError()
            }
            XCTFail("the extraction's error must be passed on")
        } catch is CancellationError {}

        XCTAssertEqual(eventIdentifier(of: replaced), event)
        XCTAssertEqual(Quarantine.properties(of: unreached), unreachedBefore)
    }

    func testSelectionAutoRenameStampsTheRenamedEntryNotTheOriginal() async throws {
        let destination = root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let original = destination.appendingPathComponent("hello.txt")
        try Data("mine".utf8).write(to: original)
        let originalBefore = Quarantine.properties(of: original)
        let plan = ExtractionQuarantine.selection(
            value, destination: destination, relativePaths: ["hello.txt"], policy: .autoRename)
        let renamed = destination.appendingPathComponent("hello 2.txt")
        try Data("incoming".utf8).write(to: renamed)

        await plan.apply()

        XCTAssertEqual(Quarantine.properties(of: original), originalBefore)
        XCTAssertEqual(eventIdentifier(of: renamed), event)
    }

    func testSelectionAutoRenameFindsARenamedEntryInAnExistingFolder() async throws {
        let destination = root.appendingPathComponent("destination")
        let folder = destination.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = folder.appendingPathComponent("nested.txt")
        try Data("mine".utf8).write(to: original)
        let originalBefore = Quarantine.properties(of: original)
        let plan = ExtractionQuarantine.selection(
            value, destination: destination, relativePaths: ["sub/nested.txt"], policy: .autoRename)
        let renamed = folder.appendingPathComponent("nested 2.txt")
        try Data("incoming".utf8).write(to: renamed)

        await plan.apply()

        XCTAssertEqual(Quarantine.properties(of: original), originalBefore)
        XCTAssertEqual(eventIdentifier(of: renamed), event)
    }

    func testSelectionStampsNestedFoldersAndEveryDescendant() async throws {
        let destination = root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let plan = ExtractionQuarantine.selection(
            value, destination: destination,
            relativePaths: ["folder", "folder/sub", "folder/sub/deep.txt"],
            policy: .autoRename)
        let folder = destination.appendingPathComponent("folder")
        let sub = folder.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let deep = sub.appendingPathComponent("deep.txt")
        try Data("deep".utf8).write(to: deep)

        await plan.apply()

        XCTAssertEqual(eventIdentifier(of: folder), event)
        XCTAssertEqual(eventIdentifier(of: sub), event)
        XCTAssertEqual(eventIdentifier(of: deep), event)
    }

    func testOnlyTheOutermostNewItemsAreWalked() throws {
        let sub = root.appending(path: "folder/sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: root.appending(path: "folder b"), withIntermediateDirectories: true)
        // "folder b" and "folder.txt" sort around "folder/": neither is in it.
        for path in ["folder/sub/deep.txt", "folder/top.txt", "folder b/one.txt", "folder.txt"] {
            try Data("x".utf8).write(to: root.appending(path: path))
        }
        // The folder a link leads to is never walked, so nothing under it is covered.
        try FileManager.default.createSymbolicLink(at: root.appending(path: "link"), withDestinationURL: sub)
        let paths = [
            "folder", "folder/sub", "folder/sub/deep.txt", "folder/top.txt",
            "folder b", "folder b/one.txt", "folder.txt", "link", "link/deep.txt",
        ]

        let roots = ExtractionQuarantine.recursiveRoots(of: Set(paths.map { root.appending(path: $0) }))

        XCTAssertEqual(
            Set(roots),
            Set(["folder", "folder b", "folder.txt", "link", "link/deep.txt"].map { root.appending(path: $0) }))
    }

    func testSelectionAutoRenameStampsARenamedFolderAndItsContents() async throws {
        let destination = root.appendingPathComponent("destination")
        let original = destination.appendingPathComponent("sub")
        let originalNested = original.appendingPathComponent("nested.txt")
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: originalNested)
        let originalBefore = Quarantine.properties(of: original)
        let originalNestedBefore = Quarantine.properties(of: originalNested)
        let plan = ExtractionQuarantine.selection(
            value, destination: destination, relativePaths: ["sub"], policy: .autoRename)
        let renamed = destination.appendingPathComponent("sub 2")
        let renamedNested = renamed.appendingPathComponent("deeper").appendingPathComponent("new.txt")
        try FileManager.default.createDirectory(
            at: renamedNested.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("incoming".utf8).write(to: renamedNested)

        await plan.apply()

        XCTAssertEqual(Quarantine.properties(of: original), originalBefore)
        XCTAssertEqual(Quarantine.properties(of: originalNested), originalNestedBefore)
        XCTAssertEqual(eventIdentifier(of: renamed), event)
        XCTAssertEqual(eventIdentifier(of: renamedNested.deletingLastPathComponent()), event)
        XCTAssertEqual(eventIdentifier(of: renamedNested), event)
    }

    func testSelectionIgnoresPathsThatEscapeTheDestination() async throws {
        let destination = root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let outside = root.appendingPathComponent("outside.txt")
        try Data("outside".utf8).write(to: outside)
        let outsideBefore = Quarantine.properties(of: outside)
        let plan = ExtractionQuarantine.selection(
            value, destination: destination, relativePaths: ["../outside.txt"], policy: .autoRename)

        await plan.apply()

        XCTAssertEqual(Quarantine.properties(of: outside), outsideBefore)
    }

    private func eventIdentifier(of url: URL) -> String? {
        Quarantine.properties(of: url)?.raw["LSQuarantineEventIdentifier"] as? String
    }
}
