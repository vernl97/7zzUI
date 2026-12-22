//
//  ChecksumViewTests.swift
//  7zzUITests
//
//  How the checksum window reacts to a pasted checksum.
//

import SwiftUI
import XCTest

@testable import _7zzUI

@MainActor
final class ChecksumViewTests: XCTestCase {
    private var folder: URL!
    private var window: NSWindow!
    private var savedMethods: Any?

    override func setUp() async throws {
        try await super.setUp()
        savedMethods = UserDefaults.standard.object(forKey: "ChecksumMethods")
        folder = FileManager.default.temporaryDirectory.appending(component: "ChecksumView-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["a", "b", "c"] {
            try Data(name.utf8).write(to: folder.appending(component: "\(name).txt"))
        }
    }

    override func tearDown() async throws {
        window?.contentView = nil
        window = nil
        UserDefaults.standard.set(savedMethods, forKey: "ChecksumMethods")
        if let folder { try? FileManager.default.removeItem(at: folder) }
        try await super.tearDown()
    }

    private func model() -> ChecksumModel {
        let urls = ["a", "b", "c"].map { folder.appending(component: "\($0).txt") }
        let model = ChecksumModel(source: .files(urls))
        model.methods = ["CRC32"]
        return model
    }

    /// Never put on screen: the table only has to exist and lay out.
    private func show(_ model: ChecksumModel) {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 400), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ChecksumView(model: model))
        window.layoutIfNeeded()
    }

    private func table(in view: NSView?) -> NSTableView? {
        guard let view else { return nil }
        if let table = view as? NSTableView { return table }
        return view.subviews.lazy.compactMap { self.table(in: $0) }.first
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), what)
    }

    func testAChecksumPastedBeforeTheResultsSelectsItsRow() async throws {
        let model = model()
        model.expected = "71beeff9"  // CRC32 of "b"
        show(model)
        model.run()

        try await wait("the results arrive") { model.report != nil }
        XCTAssertEqual(model.matches?.count, 1)
        let row = try XCTUnwrap(model.files.firstIndex { $0.path.hasSuffix("b.txt") })
        try await wait("the matching row is selected") {
            table(in: window.contentView)?.selectedRowIndexes == IndexSet(integer: row)
        }
    }

    func testMatchMarksFollowThePastedChecksum() async throws {
        let model = model()
        model.run()
        try await wait("the results arrive") { model.report != nil }
        let item = try XCTUnwrap(model.files.first { $0.path.hasSuffix("b.txt") })

        var changes = 0
        func track() -> Bool {
            withObservationTracking {
                model.isMatch(item, method: "CRC32")
            } onChange: {
                MainActor.assumeIsolated { changes += 1 }
            }
        }
        XCTAssertFalse(track())
        model.expected = "71beeff"
        XCTAssertEqual(changes, 0, "typing that matches nothing leaves the cells alone")
        model.expected = "71beeff9"
        XCTAssertEqual(changes, 1)
        XCTAssertTrue(track())
        model.expected = ""
        XCTAssertEqual(changes, 2, "clearing the field takes the mark away")
        XCTAssertFalse(track())
    }
}
