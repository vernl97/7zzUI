//
//  ThumbnailProvider.swift
//  7zzUIThumbnail
//
//  The Finder's icon for an archive: a page in its format's colour, with
//  the format's name across it.
//

import AppKit
import QuickLookThumbnailing

final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ handler: @escaping (QLThumbnailReply?, Error?) -> Void
    ) {
        // A page, a little taller than wide, as the Finder draws documents.
        let height = request.maximumSize.height
        let width = min((height * 0.78).rounded(), request.maximumSize.width)
        let size = CGSize(width: width, height: height)
        guard size.width > 0, size.height > 0 else {
            handler(nil, nil)
            return
        }
        let icon = ArchiveIcon(fileName: request.fileURL.lastPathComponent)
        // The cache is keyed in whole pixels, so the point size at the
        // request's scale is rounded to integral pixels first.
        let scale = request.scale > 0 ? request.scale : 1
        let pixelWidth = Int((size.width * scale).rounded())
        let pixelHeight = Int((size.height * scale).rounded())

        let reply = QLThumbnailReply(contextSize: size) { context in
            // Quick Look's context is sized in pixels, and its transform is
            // not promised to carry the request's scale: map whatever it
            // covers to points, the units the icon is drawn in.
            let covered = Self.drawingBounds(for: context, fallback: size)
            context.translateBy(x: covered.minX, y: covered.minY)
            let fit = CGSize(width: covered.width / size.width, height: covered.height / size.height)
            context.scaleBy(x: fit.width, y: fit.height)
            let bounds = CGRect(origin: .zero, size: size)
            if let image = icon.cachedImage(pixelWidth: pixelWidth, pixelHeight: pixelHeight, scale: scale) {
                context.interpolationQuality = .high
                context.draw(image, in: bounds)
            } else {
                icon.draw(in: bounds, context: context, shadowScale: fit.height)
            }
            return true
        }
        // Our drawing is already the whole icon: ask for the plain flavour so
        // the Finder shows it on a transparent ground instead of framing it
        // on a white page. The setter is not public, hence the guard.
        if reply.responds(to: NSSelectorFromString("setIconFlavor:")) {
            reply.setValue(0, forKey: "iconFlavor")
        }
        handler(reply, nil)
    }

    private static func drawingBounds(for context: CGContext, fallback: CGSize) -> CGRect {
        let bounds = context.boundingBoxOfClipPath
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0 else {
            return CGRect(origin: .zero, size: fallback)
        }
        return bounds
    }
}
