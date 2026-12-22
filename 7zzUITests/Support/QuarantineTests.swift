//
//  QuarantineTests.swift
//  7zzUITests
//
//  Reading quarantine properties and copying them onto a tree.
//

import SevenZipCore
import XCTest

@testable import _7zzUI

final class QuarantineTests: XCTestCase {
    private var root: URL!
    private let event = "11111111-2222-3333-4444-555555555555"

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("QuarantineTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        root = nil
    }

    func testPropertiesAreNilForAMissingPath() {
        XCTAssertNil(Quarantine.properties(of: root.appendingPathComponent("missing.txt")))
    }

    func testPropertiesReadWhatWasWritten() throws {
        let file = root.appendingPathComponent("downloaded.zip")
        try Data("archive".utf8).write(to: file)
        try installQuarantine(on: file)
        let read = try XCTUnwrap(Quarantine.properties(of: file))

        XCTAssertEqual(read.raw["LSQuarantineEventIdentifier"] as? String, event)
    }

    func testApplyCopiesToFilesFoldersAndNestedItems() throws {
        let source = root.appendingPathComponent("source.zip")
        try Data("archive".utf8).write(to: source)
        try installQuarantine(on: source)
        let folder = root.appendingPathComponent("result")
        let nested = folder.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let top = folder.appendingPathComponent("top.txt")
        let deep = nested.appendingPathComponent("deep.txt")
        try Data("top".utf8).write(to: top)
        try Data("deep".utf8).write(to: deep)

        let expected = try XCTUnwrap(Quarantine.properties(of: source))
        Quarantine.apply(expected, to: folder)

        XCTAssertEqual(eventIdentifier(of: folder), event)
        XCTAssertEqual(eventIdentifier(of: top), event)
        XCTAssertEqual(eventIdentifier(of: nested), event)
        XCTAssertEqual(eventIdentifier(of: deep), event)
    }

    func testApplyLeavesSymlinksAndWhatTheyPointAtAlone() throws {
        let source = root.appendingPathComponent("source.zip")
        let outside = root.appendingPathComponent("outside.txt")
        try Data("archive".utf8).write(to: source)
        try Data("outside".utf8).write(to: outside)
        try installQuarantine(on: source)
        let expected = try XCTUnwrap(Quarantine.properties(of: source))
        let outsideBefore = Quarantine.properties(of: outside)
        let folder = root.appendingPathComponent("result")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let link = folder.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let linkBefore = Quarantine.properties(of: link)

        Quarantine.apply(expected, to: folder)

        XCTAssertEqual(eventIdentifier(of: folder), event)
        XCTAssertEqual(
            Quarantine.properties(of: outside), outsideBefore,
            "the symlink target must not be followed")
        XCTAssertEqual(Quarantine.properties(of: link), linkBefore)
    }

    func testApplyDirectStampsOnlyTheFolderItself() throws {
        let source = root.appendingPathComponent("source.zip")
        try Data("archive".utf8).write(to: source)
        try installQuarantine(on: source)
        let expected = try XCTUnwrap(Quarantine.properties(of: source))
        let folder = root.appendingPathComponent("result")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let child = folder.appendingPathComponent("child.txt")
        try Data("child".utf8).write(to: child)
        let childBefore = Quarantine.properties(of: child)

        Quarantine.applyDirect(expected, to: folder)

        XCTAssertEqual(eventIdentifier(of: folder), event)
        XCTAssertEqual(Quarantine.properties(of: child), childBefore)
    }

    private func installQuarantine(on url: URL) throws {
        var values = URLResourceValues()
        values.quarantineProperties = [
            "LSQuarantineAgentName": "Safari",
            "LSQuarantineAgentBundleIdentifier": "com.apple.Safari",
            "LSQuarantineType": "LSQuarantineTypeWebDownload",
            "LSQuarantineTimeStamp": Date(timeIntervalSince1970: 1_700_000_000),
            "LSQuarantineEventIdentifier": event,
        ]
        var copy = url
        try copy.setResourceValues(values)
    }

    private func eventIdentifier(of url: URL) -> String? {
        Quarantine.properties(of: url)?.raw["LSQuarantineEventIdentifier"] as? String
    }
}
