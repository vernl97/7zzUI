//
//  ColumnHeaderStyle.swift
//  7zzUI
//
//  The column headers as the Finder draws them: flat, with no cell
//  backgrounds or dividers of their own, so they read as part of the
//  toolbar above the list, and only the column the list is sorted by in
//  the primary colour, with its sort arrow.
//
//  SwiftUI's `Table` has no API for its header, but it is an `NSTableView`
//  underneath, so the header cells are swapped from the side, the way
//  DragOut.swift reaches the same table for drags.
//

import AppKit
import SwiftUI

extension View {
    func finderTableStyle(iconSize: CGFloat? = nil) -> some View {
        self
            .tableStyle(.inset(alternatesRowBackgrounds: true))
            .background {
                ColumnHeaderStyler(iconSize: iconSize)
            }
    }
}

struct ColumnHeaderStyler: NSViewRepresentable {
    var iconSize: CGFloat? = nil

    func makeNSView(context: Context) -> StylerView {
        let view = StylerView()
        view.iconSize = iconSize
        return view
    }

    func updateNSView(_ view: StylerView, context: Context) {
        // Called whenever the sort order or icon size changes, which is
        // when the headers or row heights have to be updated.
        view.iconSize = iconSize
        view.scheduleRestyle()
    }
}

final class StylerView: NSView {
    var iconSize: CGFloat?
    private var appliedIconSize: CGFloat?
    private(set) weak var cachedTable: NSTableView?
    private var restyleScheduled = false
    private(set) var restyleCount = 0
    private var appliedSortDescriptors: [NSSortDescriptor]?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        cachedTable = nil
        scheduleRestyle()
        removeMonitor()
        if window != nil { installMonitor() }
    }

    // SwiftUI's header view doesn't reliably report the press through the
    // header cell, so the pressed column is derived from the mouse events.
    // nonisolated(unsafe) only so the deinit can remove it: views are torn
    // down on the main thread, and `isolated deinit` needs macOS 15.4.
    nonisolated(unsafe) private var monitor: Any?
    private var pressedCell: (cell: FinderHeaderCell, view: NSView)?

    private func installMonitor() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            self?.handle(event)
            return event
        }
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

    // Like the Finder, the first (Name) column stays put: it can't be
    // dragged and no other column can be dropped in front of it. SwiftUI owns
    // the table's delegate, so this is enforced around the mouse tracking.
    private var lockedFirst: (table: NSTableView, column: NSTableColumn, reordering: Bool)?

    private func handle(_ event: NSEvent) {
        if event.type == .leftMouseUp {
            if let l = lockedFirst {
                l.table.allowsColumnReordering = l.reordering
                if let now = l.table.tableColumns.firstIndex(of: l.column), now != 0 {
                    l.table.moveColumn(now, toColumn: 0)
                }
                lockedFirst = nil
            }
            if let p = pressedCell { p.cell.setPressed(false, in: p.view) }
            pressedCell = nil
            return
        }
        guard event.window === window, let table = nearestTable(), let header = table.headerView else { return }
        let point = header.convert(event.locationInWindow, from: nil)
        guard header.bounds.contains(point) else { return }
        lockLastColumnEdge(table)
        let index = header.column(at: point)
        if index >= 0, index < table.tableColumns.count,
            let first = table.tableColumns.first(where: { !$0.isHidden })
        {
            lockedFirst = (table, first, table.allowsColumnReordering)
            if table.tableColumns[index] === first { table.allowsColumnReordering = false }
        }
        guard index >= 0, index < table.tableColumns.count,
            let cell = table.tableColumns[index].headerCell as? FinderHeaderCell
        else { return }
        pressedCell = (cell, header)
        cell.setPressed(true, in: header)
    }

    func scheduleRestyle() {
        guard !restyleScheduled else { return }
        restyleScheduled = true
        // After SwiftUI has finished updating the table's columns.
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.restyleScheduled = false
            self.restyle()
        }
    }

    // The last visible column has no neighbour to its right, so Finder gives
    // it no resize handle on that edge; otherwise the empty strip after it
    // reads (and drags) like one more column. It still follows the window
    // width through autoresizing.
    @discardableResult
    private func lockLastColumnEdge(_ table: NSTableView) -> Bool {
        let visible = table.tableColumns.filter { !$0.isHidden }
        var changed = false
        for column in visible {
            let mask: NSTableColumn.ResizingOptions =
                column === visible.last
                ? .autoresizingMask : [.autoresizingMask, .userResizingMask]
            if column.resizingMask != mask {
                column.resizingMask = mask
                changed = true
            }
        }
        if changed, let header = table.headerView {
            header.window?.invalidateCursorRects(for: header)
        }
        return changed
    }

    private func restyle() {
        restyleCount += 1
        guard let table = nearestTable() else { return }
        var changed = lockLastColumnEdge(table)
        for column in table.tableColumns where !(column.headerCell is FinderHeaderCell) {
            let old = column.headerCell
            let cell = FinderHeaderCell(textCell: old.stringValue)
            cell.alignment = old.alignment
            cell.font = old.font
            column.headerCell = cell
            changed = true
        }
        let descriptors = table.sortDescriptors
        if appliedSortDescriptors != descriptors {
            appliedSortDescriptors = descriptors
            changed = true
        }
        if changed { table.headerView?.needsDisplay = true }

        if let iconSize, appliedIconSize != iconSize {
            appliedIconSize = iconSize
            if !table.usesAutomaticRowHeights {
                table.rowHeight = max(24, iconSize + 8)
            }
            if table.numberOfRows > 0 {
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
            }
        }
    }

    private func nearestTable() -> NSTableView? {
        if let cachedTable, cachedTable.window === window { return cachedTable }
        var ancestor = superview
        while let view = ancestor {
            if let found = Self.table(in: view) {
                cachedTable = found
                return found
            }
            ancestor = view.superview
        }
        guard let root = window?.contentView else { return nil }
        guard let found = Self.table(in: root) else { return nil }
        cachedTable = found
        return found
    }

    private static func table(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView, table.headerView != nil { return table }
        for subview in view.subviews {
            if let found = table(in: subview) { return found }
        }
        return nil
    }
}

final class FinderHeaderCell: NSTableHeaderCell {
    // Own pressed flag: the header view only reaches `highlight(_:)` on some
    // OS versions, and `isHighlighted` is not always redrawn while the mouse
    // is held, so the click showed no feedback at all.
    private(set) var isPressed = false

    func setPressed(_ flag: Bool, in view: NSView) {
        guard isPressed != flag else { return }
        isPressed = flag
        view.setNeedsDisplay(view.bounds)  // whole header: the neighbour's divider changes too
        view.displayIfNeeded()
    }

    override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView) {
        isHighlighted = flag
        setPressed(flag, in: controlView)
    }

    override func trackMouse(
        with theEvent: NSEvent, in cellFrame: NSRect, of controlView: NSView, untilMouseUp flag: Bool
    ) -> Bool {
        setPressed(true, in: controlView)
        defer { setPressed(false, in: controlView) }
        return super.trackMouse(with: theEvent, in: cellFrame, of: controlView, untilMouseUp: flag)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let pressed = isPressed || isHighlighted
        if pressed {
            NSColor.labelColor.withAlphaComponent(0.05).setFill()
            cellFrame.fill()
            // Finder outlines the pressed column with full-height lines on
            // both sides (the usual dividers are shorter).
            NSColor.separatorColor.setFill()
            NSRect(x: cellFrame.minX, y: cellFrame.minY, width: 1, height: cellFrame.height).fill()
            NSRect(x: cellFrame.maxX - 1, y: cellFrame.minY, width: 1, height: cellFrame.height).fill()
        }

        let table = (controlView as? NSTableHeaderView)?.tableView
        let sorting = table?.sortDescriptors.first
        let column = table?.tableColumns.first { $0.headerCell === self }
        // AppKit also draws copies of this cell, with an empty title, in the
        // strips before the first and after the last column. They aren't a
        // column, so a divider there looked like one more, draggable column.
        guard column != nil else { return }
        let isSorted = sorting != nil && sorting?.key == column?.sortDescriptorPrototype?.key

        let paragraph = NSMutableParagraphStyle()
        // Finder keeps every column header leading-aligned even when numeric
        // cells underneath (like Size) are trailing-aligned.
        paragraph.alignment = .natural
        paragraph.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(
            string: stringValue,
            attributes: [
                .font: font ?? NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium),
                .foregroundColor: (isSorted || pressed) ? NSColor.labelColor : NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ])

        // Align the first visible column header directly under the green traffic
        // light when the window has one, and draw hairline dividers between
        // adjacent columns, matching Finder's list view.
        let isFirstVisible = column != nil && column === table?.tableColumns.first { !$0.isHidden }
        // The pressed column draws its own full-height edges above, so the
        // short dividers on either side of it are skipped.
        let previousPressed: Bool = {
            guard let table, let column, let i = table.tableColumns.firstIndex(of: column), i > 0,
                let previous = table.tableColumns[i - 1].headerCell as? FinderHeaderCell
            else { return false }
            return previous.isPressed
        }()
        if !isFirstVisible && !pressed && !previousPressed {
            NSColor.separatorColor.setFill()
            NSRect(
                x: cellFrame.minX, y: cellFrame.minY + 5,
                width: 1, height: max(0, cellFrame.height - 10)
            ).fill()
        }
        var frame = cellFrame.insetBy(dx: 6, dy: 0)
        if isFirstVisible,
            let window = controlView.window,
            let zoomButton = window.standardWindowButton(.zoomButton),
            !zoomButton.isHidden,
            zoomButton.superview != nil
        {
            let zoomInHeader = controlView.convert(zoomButton.bounds, from: zoomButton)
            let targetX = zoomInHeader.minX - 8
            if targetX > frame.minX, targetX < cellFrame.maxX - 24 {
                let shift = targetX - frame.minX
                frame.origin.x += shift
                frame.size.width -= shift
            }
        }
        if isSorted { frame.size.width -= 14 }
        let height = text.size().height
        text.draw(
            in: NSRect(
                x: frame.minX, y: frame.midY - height / 2,
                width: max(0, frame.width), height: height))

        if isSorted, let sorting {
            drawSortIndicator(
                withFrame: cellFrame, in: controlView,
                ascending: sorting.ascending, priority: 0)
        }
    }
}
