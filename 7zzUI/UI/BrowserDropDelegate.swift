//
//  BrowserDropDelegate.swift
//  7zzUI
//
//  Dropping files onto the browser's table. The row under the pointer is
//  the folder they go into; anywhere else is the open folder, as it was
//  before. SwiftUI's `onDrop` cannot see rows, so the table underneath is
//  hit-tested and its row tags answer which entry is under the pointer.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BrowserDropDelegate: DropDelegate {
    let browser: ArchiveBrowser
    @Binding var isTargeted: Bool
    @Binding var hoveredTarget: ArchiveNode?

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.fileURL])
    }

    func dropEntered(info: DropInfo) {
        isTargeted = true
        hoveredTarget = target(at: info.location)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        isTargeted = true
        let target = target(at: info.location)
        if hoveredTarget !== target { hoveredTarget = target }
        // Refused under the pointer too, not only in the hint.
        return DropProposal(operation: browser.canEdit ? .copy : .forbidden)
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
        hoveredTarget = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        guard browser.canEdit else {
            isTargeted = false
            hoveredTarget = nil
            return false
        }
        let folder = target(at: info.location) ?? hoveredTarget
        isTargeted = false
        hoveredTarget = nil
        let providers = info.itemProviders(for: [.fileURL])
        Task {
            let urls = await fileURLs(from: providers)
            guard !urls.isEmpty else { return }
            await browser.add(urls, into: folder)
        }
        return true
    }

    /// The folder the drop goes into: the row's own folder, or the folder a
    /// file sits in — which is also what dropping beside it means.
    private func target(at location: CGPoint) -> ArchiveNode? {
        guard let (table, point) = tableUnderPointer() else { return browser.currentFolder }
        var row = table.row(at: point)
        if row < 0 {
            // DropInfo's local space can differ from the table's (header,
            // insets); its y is top-down where the table is flipped.
            let fallback =
                table.isFlipped
                ? location
                : CGPoint(x: location.x, y: table.bounds.maxY - location.y)
            row = table.row(at: fallback)
        }
        guard row >= 0,
            let rowView = table.rowView(atRow: row, makeIfNecessary: false),
            let id = Self.tag(in: rowView),
            let node = browser.current?.tree.node(id)
        else { return browser.currentFolder }
        return node.isDirectory ? node : node.parent
    }

    // MARK: - The table under the pointer

    /// SwiftUI's `Table` is an `NSTableView` (an `NSOutlineView` when it
    /// outlines). The drop delegate is not a view, so the window under the
    /// pointer supplies both the table and the point in it.
    private func tableUnderPointer() -> (NSTableView, CGPoint)? {
        let screenPoint = NSEvent.mouseLocation
        let window =
            // Front to back: `windows` is in no order, and two browsers overlap.
            NSApp.orderedWindows.first { $0.isVisible && $0.frame.contains(screenPoint) }
            ?? NSApp.keyWindow
        guard let window, let content = window.contentView else { return nil }
        let point = window.convertPoint(fromScreen: screenPoint)
        var view = content.hitTest(point)
        while let current = view {
            if let table = current as? NSTableView {
                return (table, table.convert(point, from: nil))
            }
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
}
