//
//  DragOut.swift
//  7zzUI
//
//  Dragging entries out of the browser into the Finder.
//
//  SwiftUI's own drags cannot do this. They carry item providers, and what a
//  drag out of an archive needs is a file promise: the Finder says where the
//  drop landed, and only then does the entry get unpacked — into a folder the
//  sandbox would otherwise never let us write to. `NSFilePromiseProvider` is
//  the AppKit way to make that promise, and it wants an AppKit drag.
//
//  So the table stays SwiftUI's, and the gesture is watched from the side: a
//  mouse-down on a row that turns into a drag starts an AppKit session from
//  the table view underneath. A click that stays a click passes through
//  untouched, as do double-clicks and clicks with modifier keys, which is
//  where selecting belongs.
//

import AppKit
import SevenZipCore
import SwiftUI

/// Marks a row with the node it shows, so a mouse-down on the row can be
/// traced back to an entry. Sits in the name cell; draws nothing and is
/// invisible to clicks.
struct DragTag: NSViewRepresentable {
    let nodeID: ArchiveNode.ID

    func makeNSView(context: Context) -> DragTagView {
        let view = DragTagView()
        view.nodeID = nodeID
        return view
    }

    func updateNSView(_ view: DragTagView, context: Context) {
        // Rows are reused: the tag follows whatever the cell shows now.
        view.nodeID = nodeID
    }
}

final class DragTagView: NSView {
    var nodeID: ArchiveNode.ID = -1
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Installs the drag-out gesture on the window the browser's table is in.
struct ArchiveDragSource: NSViewRepresentable {
    let browser: ArchiveBrowser

    func makeNSView(context: Context) -> DragSourceView {
        let view = DragSourceView()
        view.controller.browser = browser
        return view
    }

    func updateNSView(_ view: DragSourceView, context: Context) {
        view.controller.browser = browser
    }
}

final class DragSourceView: NSView {
    let controller = DragOutController()
    private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, self.controller.dragIfNeeded(event, in: self.window) else { return event }
            // The drag has begun from this mouse-down; the table must not
            // also start tracking it as a click.
            return nil
        }
    }

    isolated deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}

/// Turns a mouse-down on a row into a drag of the selection when the pointer
/// moves far enough. What the Finder is handed when it lands is a promise,
/// fulfilled by `ArchivePromiseDelegate`.
final class DragOutController: NSObject, NSDraggingSource {
    weak var browser: ArchiveBrowser? {
        get { promises.browser }
        set { promises.browser = newValue }
    }

    /// Fulfils this drag's promises; shared code, see `ArchivePromiseDelegate`.
    private let promises = ArchivePromiseDelegate()

    /// How many rows of a drag get their own name-and-icon image. A flock of
    /// thousands draws only a readable stack; every item still carries its
    /// promise, and an ordinary drag is far below the cap.
    static let maxIndividualDragImages = 32

    /// Watches `event` until it is either a click — `false`, deliver it as
    /// usual — or a drag of one or more rows, which this starts: `true`.
    func dragIfNeeded(_ event: NSEvent, in window: NSWindow?) -> Bool {
        guard let window, event.window === window, event.clickCount == 1,
            event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
            let browser, let level = browser.current,
            let table = tableView(under: event, in: window)
        else { return false }
        let point = table.convert(event.locationInWindow, from: nil)
        let row = table.row(at: point)
        guard row >= 0, let rowView = table.rowView(atRow: row, makeIfNecessary: false),
            let clickedID = Self.tag(in: rowView),
            let clicked = level.tree.node(clickedID)
        else { return false }

        guard Self.becomesDrag(from: event) else { return false }

        // Dragging a selected row takes the whole selection, as in the
        // Finder; dragging any other row selects it and takes it alone.
        var nodes: [ArchiveNode]
        if browser.selection.contains(clickedID) {
            nodes = browser.selection.compactMap { level.tree.node($0) }
            // A folder brings what is inside it; its contents need no
            // promises of their own.
            let folders = nodes.filter(\.isDirectory).map { $0.path + "/" }
            nodes.removeAll { node in folders.contains { node.path.hasPrefix($0) } }
            nodes.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            // The clicked row leads, so the drag image starts under the pointer.
            if let position = nodes.firstIndex(where: { $0 === clicked }) {
                nodes.insert(nodes.remove(at: position), at: 0)
            }
        } else {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            nodes = [clicked]
        }

        let cell = table.frameOfCell(atColumn: 0, row: row)
        let items = Self.draggingItems(
            for: nodes, level: level.id, cell: cell, rowHeight: table.rowHeight, delegate: promises)
        table.beginDraggingSession(with: items, event: event, source: self)
        return true
    }

    /// Builds the drag items without rasterizing every row: each item gets
    /// its image lazily from `imageComponentsProvider`, and only the first
    /// few rows are described at all.
    static func draggingItems(
        for nodes: [ArchiveNode], level: ArchiveBrowser.Level.ID, cell: NSRect, rowHeight: CGFloat,
        delegate: ArchivePromiseDelegate
    ) -> [NSDraggingItem] {
        var items: [NSDraggingItem] = []
        items.reserveCapacity(nodes.count)
        var fallbackSize = NSSize(width: 320, height: max(18, ceil(rowHeight)))
        for (position, node) in nodes.enumerated() {
            let provider = ArchivePromiseDelegate.provider(for: node, from: level, delegate: delegate)
            let item = NSDraggingItem(pasteboardWriter: provider)
            let origin = NSPoint(x: cell.minX, y: cell.minY + CGFloat(position) * rowHeight)
            if position < maxIndividualDragImages {
                let description = dragImageDescription(for: node)
                if position == 0 { fallbackSize = description.size }
                item.draggingFrame = NSRect(origin: origin, size: description.size)
                item.imageComponentsProvider = {
                    let image = dragImage(from: description)
                    let component = NSDraggingImageComponent(key: .icon)
                    component.contents = image
                    component.frame = NSRect(origin: .zero, size: description.size)
                    return [component]
                }
            } else {
                item.draggingFrame = NSRect(origin: origin, size: fallbackSize)
            }
            items.append(item)
        }
        return items
    }

    // MARK: NSDraggingSource

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        // A copy, and only out of the app: nothing in 7zzUI takes promises,
        // and the entries stay in the archive whatever the drop.
        context == .outsideApplication ? .copy : []
    }

    // MARK: Pieces

    /// Kept for the drag-retry tests; the promise delegate does the copying.
    nonisolated static func deliver(
        _ source: URL, to destination: URL, quarantine: Quarantine.Properties? = nil
    ) throws {
        try ArchivePromiseDelegate.deliver(source, to: destination, quarantine: quarantine)
    }

    /// The table view under the pointer, if the pointer is on one. SwiftUI's
    /// `Table` is an `NSTableView` (an `NSOutlineView` with an outline)
    /// underneath.
    private func tableView(under event: NSEvent, in window: NSWindow) -> NSTableView? {
        guard let content = window.contentView else { return nil }
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        var view = content.hitTest(point)
        while let current = view {
            if let table = current as? NSTableView { return table }
            view = current.superview
        }
        return nil
    }

    private static func tag(in view: NSView) -> ArchiveNode.ID? {
        if let tag = view as? DragTagView { return tag.nodeID }
        for subview in view.subviews {
            if let id = tag(in: subview) { return id }
        }
        return nil
    }

    /// Follows the button until it is let go — a click — or the pointer has
    /// moved far enough to mean a drag. Nothing is taken off the queue but
    /// the small moves on the way: the mouse-up of a click stays there for
    /// the table.
    private static func becomesDrag(from event: NSEvent) -> Bool {
        let start = event.locationInWindow
        while true {
            guard
                let next = NSApp.nextEvent(
                    matching: [.leftMouseUp, .leftMouseDragged],
                    until: .distantFuture, inMode: .eventTracking,
                    dequeue: false)
            else { return false }
            if next.type == .leftMouseUp { return false }
            _ = NSApp.nextEvent(
                matching: .leftMouseDragged, until: .distantFuture,
                inMode: .eventTracking, dequeue: true)
            let moved = hypot(next.locationInWindow.x - start.x, next.locationInWindow.y - start.y)
            if moved >= 4 { return true }
        }
    }

    private struct DragImageDescription {
        let icon: NSImage
        let name: NSAttributedString
        let textSize: NSSize
        let size: NSSize
    }

    /// Icon and name, as the Finder draws a dragged file.
    private static func dragImageDescription(for node: ArchiveNode) -> DragImageDescription {
        let icon = FileIcons.icon(for: node)
        let name = NSAttributedString(
            string: node.name,
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
                .foregroundColor: NSColor.labelColor,
            ])
        let textSize = name.size()
        let size = NSSize(width: min(20 + ceil(textSize.width), 320), height: max(18, ceil(textSize.height)))
        return DragImageDescription(icon: icon, name: name, textSize: textSize, size: size)
    }

    private static func dragImage(from description: DragImageDescription) -> NSImage {
        NSImage(size: description.size, flipped: false) { rect in
            description.icon.draw(in: NSRect(x: 0, y: (rect.height - 16) / 2, width: 16, height: 16))
            description.name.draw(
                with: NSRect(
                    x: 20, y: (rect.height - description.textSize.height) / 2,
                    width: rect.width - 20, height: description.textSize.height),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            return true
        }
    }
}
