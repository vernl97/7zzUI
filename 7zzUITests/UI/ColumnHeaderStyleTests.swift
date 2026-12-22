//
//  ColumnHeaderStyleTests.swift
//  7zzUITests
//
//  The header styler coalesces bursts of updates, caches the table it found,
//  and leaves the header alone when nothing it draws has changed.
//

import AppKit
import XCTest

@testable import _7zzUI

@MainActor
final class ColumnHeaderStyleTests: XCTestCase {
    private var window: NSWindow!
    private var table: NSTableView!
    private var styler: StylerView!

    override func setUp() async throws {
        try await super.setUp()
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        table = NSTableView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.title = "Name"
        table.addTableColumn(column)
        table.headerView = NSTableHeaderView()
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        scroll.documentView = table
        let root = NSView(frame: window.contentView?.bounds ?? .zero)
        root.addSubview(scroll)
        styler = StylerView(frame: .zero)
        root.addSubview(styler)
        window.contentView = root
    }

    override func tearDown() async throws {
        window?.contentView = nil
        window = nil
        table = nil
        styler = nil
        try await super.tearDown()
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), what)
    }

    func testABurstOfUpdatesRunsOneRestyleAndCachesTheTable() async throws {
        let baseline = styler.restyleCount
        styler.iconSize = 32
        for _ in 0..<10 { styler.scheduleRestyle() }

        try await wait("one coalesced restyle") { styler.restyleCount == baseline + 1 }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(styler.restyleCount, baseline + 1)
        XCTAssertTrue(styler.cachedTable === table)
        XCTAssertTrue(table.tableColumns[0].headerCell is FinderHeaderCell)
        XCTAssertEqual(table.rowHeight, 40)
    }

    func testAnUnchangedRestyleLeavesHeaderDisplayAlone() async throws {
        styler.iconSize = 32
        let baseline = styler.restyleCount
        styler.scheduleRestyle()
        try await wait("first restyle") { styler.restyleCount == baseline + 1 }
        let header = try XCTUnwrap(table.headerView)
        header.needsDisplay = false

        styler.scheduleRestyle()
        try await wait("second restyle") { styler.restyleCount == baseline + 2 }

        XCTAssertFalse(header.needsDisplay, "nothing the styler draws changed")
    }
}
