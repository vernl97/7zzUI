//
//  ArchiveListingHTML.swift
//  7zzUIPreview
//
//  The page itself: the folder tree, the cached Finder icons and the style.
//  Kept apart from ArchiveListing so that file stays about reading the
//  archive and this one about what Quick Look draws.
//

import AppKit
import Foundation
import SevenZipCore
import UniformTypeIdentifiers

/// Renders an archive's visible entries as nested, open folder sections.
struct ArchiveListingHTML {
    let title: String
    let summary: String
    let entries: [ArchivePreviewEntry]
    let totalCount: Int
    let byteFormatter: ByteCountFormatter

    func page() -> String {
        let tree = ArchivePreviewTree(entries: entries)
        let dateFormatter = ArchiveListingFormat.rowDateFormatter()
        let lockIcon = Self.lockIcon
        var icons = IconTable()
        let body = render(
            tree, icons: &icons, dateFormatter: dateFormatter, lockIcon: lockIcon)
        let more =
            totalCount > ArchiveListing.maximumRows
            ? "<p class=\"more\">\(ArchiveListingFormat.escape(Self.truncationNote(totalCount)))</p>"
            : ""
        let iconCSS = icons.css
        return """
            <!DOCTYPE html>
            <html><head><meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <style>
              :root { color-scheme: light dark; --text: #1d1d1f; --dim: #6e6e73;
                --line: rgba(0,0,0,.12); --bg: #fff; --hover: rgba(0,0,0,.045);
                --marker: #8e8e93; }
              @media (prefers-color-scheme: dark) {
                :root { --text: #f5f5f7; --dim: #98989d; --line: rgba(255,255,255,.14);
                  --bg: #1e1e1e; --hover: rgba(255,255,255,.06); }
              }
              * { box-sizing: border-box; }
              html { background: var(--bg); }
              body { margin: 0; padding: 16px 20px 24px; background: var(--bg);
                color: var(--text); font: 13px/1.35 -apple-system, BlinkMacSystemFont, sans-serif; }
              h1 { margin: 0 0 2px; font-size: 17px; font-weight: 600; line-height: 1.25;
                overflow-wrap: anywhere; }
              p.summary { margin: 0 0 12px; color: var(--dim); overflow-wrap: anywhere; }
              details.folder > summary { display: flex; align-items: center; gap: 6px;
                padding: 3px 6px; border-radius: 5px; list-style: none; }
              summary::-webkit-details-marker { display: none; }
              summary::before { content: ""; flex: none; width: 0; height: 0;
                border-left: 5px solid var(--marker); border-top: 4px solid transparent;
                border-bottom: 4px solid transparent; transform: rotate(90deg);
                transition: transform .12s ease; }
              details:not([open]) > summary::before { transform: rotate(0); }
              details.folder > summary:hover, .row:hover { background: var(--hover); }
              .children { margin-left: 10px; padding-left: 10px; border-left: 1px solid var(--line); }
              .row { display: flex; align-items: center; gap: 6px; padding: 3px 6px;
                border-radius: 5px; }
              .name { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis;
                white-space: nowrap; }
              .meta, .size, .date { color: var(--dim); white-space: nowrap;
                font-variant-numeric: tabular-nums; }
              .size { width: 82px; text-align: right; }
              .date { width: 132px; text-align: right; }
              .icon { flex: none; width: 16px; height: 16px; background-size: 16px 16px;
                background-repeat: no-repeat; background-position: center; display: inline-block; }
              .lock { flex: none; width: 12px; height: 12px; margin-left: 5px;
                color: var(--dim); vertical-align: -1px; }
              p.more { margin: 16px 0 0; padding-top: 10px; border-top: 1px solid var(--line);
                color: var(--dim); font-style: italic; }
              @media (max-width: 520px) { .date { display: none; } .size { width: 70px; } }
              \(iconCSS)
            </style></head>
            <body><h1>\(title)</h1><p class="summary">\(summary)</p>
            \(body)\(more)</body></html>
            """
    }

    // MARK: - Rendering

    private enum RenderStep {
        case node(Int)
        case closeFolder
    }

    /// Renders the flat tree iteratively so a deep chain never grows the call
    /// stack. Folder counts and sizes come from the tree's own totals.
    private func render(
        _ tree: ArchivePreviewTree, icons: inout IconTable, dateFormatter: DateFormatter,
        lockIcon: String
    ) -> String {
        var pieces: [String] = []
        pieces.reserveCapacity(tree.nodes.count * 2)
        var stack: [RenderStep] = [.node(tree.rootIndex)]
        while let step = stack.popLast() {
            switch step {
            case .closeFolder:
                pieces.append("</div></details>")
            case .node(let index):
                let node = tree.nodes[index]
                if index == tree.rootIndex {
                    for child in node.children.reversed() {
                        stack.append(.node(child))
                    }
                } else if node.isDirectory {
                    let icon = Self.iconHTML(
                        class: icons.classFor(extension: "", isDirectory: true))
                    let lock = node.isEncrypted ? lockIcon : ""
                    let countText =
                        node.fileCount == 1
                        ? String(localized: "1 file")
                        : String(localized: "\(node.fileCount) files")
                    let size = ArchiveListingFormat.bytes(node.totalSize, using: byteFormatter)
                    pieces.append(
                        """
                        <details open class="folder"><summary>\(icon)<span class="name">\(ArchiveListingFormat.escape(node.name))\(lock)</span><span class="meta">\(countText) · \(size)</span></summary><div class="children">
                        """
                    )
                    stack.append(.closeFolder)
                    for child in node.children.reversed() {
                        stack.append(.node(child))
                    }
                } else {
                    let ext = (node.name as NSString).pathExtension
                    let icon = Self.iconHTML(
                        class: icons.classFor(extension: ext, isDirectory: false))
                    let lock = node.isEncrypted ? lockIcon : ""
                    let size =
                        node.size.map { ArchiveListingFormat.bytes($0, using: byteFormatter) } ?? ""
                    let date = node.modificationDate.map { dateFormatter.string(from: $0) } ?? ""
                    pieces.append(
                        """
                        <div class="row">\(icon)<span class="name">\(ArchiveListingFormat.escape(node.name))\(lock)</span>\
                        <span class="size">\(size)</span><span class="date">\(ArchiveListingFormat.escape(date))</span></div>

                        """
                    )
                }
            }
        }
        return pieces.joined()
    }

    // MARK: - Icons

    private static func iconHTML(class iconClass: String) -> String {
        "<span class=\"icon \(iconClass)\" aria-hidden=\"true\"></span>"
    }

    /// Deduplicates icons into generated CSS classes, so each distinct image
    /// is inlined once in the page instead of once per row.
    private struct IconTable {
        private var classesByURI: [String: String] = [:]
        private var rules: [String] = []

        mutating func classFor(extension ext: String, isDirectory: Bool) -> String {
            let uri = IconCache.uri(for: ext, isDirectory: isDirectory)
            if let existing = classesByURI[uri] {
                return existing
            }
            let name = "i\(rules.count)"
            classesByURI[uri] = name
            rules.append(".\(name) { background-image: url(\"\(uri)\"); }")
            return name
        }

        var css: String { rules.joined(separator: "\n") }
    }

    /// Finder icons as base64 PNGs, keyed by kind and lowercased extension,
    /// so a page of hundreds of files converts one icon per kind instead of
    /// one per row.
    private enum IconCache {
        /// `NSCache` is thread-safe and self-evicting; `nonisolated(unsafe)`
        /// only tells Swift 6 that, as with the thumbnail cache.
        nonisolated(unsafe) private static let cache: NSCache<NSString, NSString> = {
            let cache = NSCache<NSString, NSString>()
            cache.countLimit = 128
            cache.totalCostLimit = 2 * 1024 * 1024
            return cache
        }()

        static func uri(for ext: String, isDirectory: Bool) -> String {
            if isDirectory {
                return cached("dir:", type: .folder)
            }
            if ext.isEmpty {
                return cached("file:", type: .data)
            }
            let key = "ext:" + ext.lowercased()
            if let cached = cache.object(forKey: key as NSString) {
                return cached as String
            }
            // An extension no app declares or opens gets the blank page. Its
            // icon is slow to draw (about 9 ms), and an archive can hold
            // hundreds of made-up extensions. One that some app opens keeps
            // that app's document icon, declared or not.
            if let type = UTType(filenameExtension: ext),
                !type.isDynamic || NSWorkspace.shared.urlForApplication(toOpen: type) != nil
            {
                return cached(key, type: type)
            }
            let uri = cached("file:", type: .data)
            cache.setObject(uri as NSString, forKey: key as NSString, cost: uri.utf8.count)
            return uri
        }

        private static func cached(_ key: String, type: UTType) -> String {
            if let cached = cache.object(forKey: key as NSString) {
                return cached as String
            }
            let png = pngData(for: NSWorkspace.shared.icon(for: type))?.base64EncodedString() ?? ""
            let uri = "data:image/png;base64," + png
            cache.setObject(uri as NSString, forKey: key as NSString, cost: uri.utf8.count)
            return uri
        }

        /// 16 points on a 32-pixel bitmap: the page draws the icon at
        /// 16 CSS pixels, and the extra pixels keep it crisp on Retina.
        private static func pngData(for image: NSImage) -> Data? {
            let side = 32
            guard
                let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                let context = NSGraphicsContext(bitmapImageRep: rep)
            else { return nil }
            rep.size = NSSize(width: 16, height: 16)
            let previous = NSGraphicsContext.current
            NSGraphicsContext.current = context
            context.imageInterpolation = .high
            image.draw(
                in: NSRect(x: 0, y: 0, width: 16, height: 16), from: .zero, operation: .sourceOver,
                fraction: 1)
            NSGraphicsContext.current = previous
            return rep.representation(using: .png, properties: [:])
        }
    }

    /// Inline so the page still has no external assets; `currentColor`
    /// follows the light and dark secondary label colour.
    private static var lockIcon: String {
        let label = ArchiveListingFormat.escape(String(localized: "Encrypted"))
        return """
            <svg class="lock" width="12" height="12" viewBox="0 0 16 16" role="img" aria-label="\(label)">\
            <path d="M4.5 7V5.25a3.5 3.5 0 0 1 7 0V7" fill="none" stroke="currentColor" \
            stroke-width="1.5" stroke-linecap="round"/><rect x="2.75" y="7" width="10.5" height="7" \
            rx="2" fill="currentColor"/></svg>
            """
    }

    private static func truncationNote(_ totalCount: Int) -> String {
        String(
            localized:
                "Showing \(ArchiveListing.maximumRows) of \(totalCount) entries — open in 7zzUI to browse all"
        )
    }
}
