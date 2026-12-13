//
//  ArchiveIcon.swift
//  7zzUIThumbnail
//
//  A page in the colour of its format with the format's name across it, so
//  a folder of archives sorts itself by eye. Read from the file name alone:
//  nothing is opened, which keeps a folder of large archives quick to show.
//

import AppKit

struct ArchiveIcon {
    let label: String
    let color: NSColor

    init(fileName: String) {
        let kind = Kind(fileName: fileName)
        label = kind.label
        color = kind.color
    }

    // MARK: - Cached rendering

    /// Rendered icons, keyed by label, colour and integral pixel size.
    /// `NSCache` is thread-safe and self-evicting under memory pressure;
    /// Swift 6 cannot prove that (`nonisolated(unsafe)`), which is the only
    /// reason for the attribute.
    nonisolated(unsafe) private static let imageCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 128
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    /// Packed red/green/blue per colour, so a cache lookup does not build
    /// a converted colour just to make its key. Keyed by colour value;
    /// there are only the palette's handful of colours.
    nonisolated(unsafe) private static let colorKeyCache: NSCache<NSColor, NSNumber> = {
        let cache = NSCache<NSColor, NSNumber>()
        cache.countLimit = 64
        return cache
    }()

    /// Label fonts by size, so repeated renders at the same icon size do
    /// not redo the system-font descriptor match for every sizing step.
    nonisolated(unsafe) private static let fontCache: NSCache<NSNumber, NSFont> = {
        let cache = NSCache<NSNumber, NSFont>()
        cache.countLimit = 256
        return cache
    }()

    /// The icon rendered at an integral pixel size, or the cached render of
    /// it. Finder asks for the same format at the same size for every file
    /// in a folder, so after the first request this is a cache hit instead
    /// of gradients, shadows and a font-sizing loop for every file.
    /// Rendering offscreen and drawing the result back produces the same
    /// pixels as drawing the vector directly.
    func cachedImage(pixelWidth: Int, pixelHeight: Int, scale: CGFloat) -> NSImage? {
        guard pixelWidth > 0, pixelHeight > 0, scale > 0 else { return nil }
        let key = cacheKey(pixelWidth: pixelWidth, pixelHeight: pixelHeight, scale: scale) as NSString
        if let cached = Self.imageCache.object(forKey: key) {
            return cached
        }
        let pointSize = CGSize(width: CGFloat(pixelWidth) / scale, height: CGFloat(pixelHeight) / scale)
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: pixelWidth, pixelsHigh: pixelHeight,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        rep.size = pointSize
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        // The current context is per-thread: draw offscreen, then put back
        // whatever was current (QuickLook's, when called from its block).
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = context
        draw(in: CGRect(origin: .zero, size: pointSize))
        NSGraphicsContext.current = previous
        let image = NSImage(size: pointSize)
        image.addRepresentation(rep)
        Self.imageCache.setObject(image, forKey: key, cost: pixelWidth * pixelHeight * 4)
        return image
    }

    private func cacheKey(pixelWidth: Int, pixelHeight: Int, scale: CGFloat) -> String {
        // The label alone does not fix the colour (an unknown `.gzip`
        // extension also reads "GZIP", but in slate), so it is in the key.
        let scalePercent = Int((scale * 100).rounded())
        return "\(label)\u{1F}\(pixelWidth)x\(pixelHeight)@\(scalePercent)\u{1F}\(packedColor)"
    }

    /// The colour's device-RGB components packed into one integer.
    /// Converted once per colour and then read back from `colorKeyCache`,
    /// so a hit on `imageCache` builds no colour at all.
    private var packedColor: Int {
        if let cached = Self.colorKeyCache.object(forKey: color) {
            return cached.intValue
        }
        let rgb = color.usingColorSpace(.deviceRGB) ?? color
        let red = Int((rgb.redComponent * 255).rounded())
        let green = Int((rgb.greenComponent * 255).rounded())
        let blue = Int((rgb.blueComponent * 255).rounded())
        let packed = (red << 16) | (green << 8) | blue
        Self.colorKeyCache.setObject(NSNumber(value: packed), forKey: color)
        return packed
    }

    func draw(in bounds: CGRect) {
        // A page, a little taller than wide, centred in whatever we are given.
        let height = bounds.height * 0.96
        let width = min(bounds.width * 0.96, height * 0.78)
        let page = CGRect(
            x: bounds.midX - width / 2, y: bounds.midY - height / 2,
            width: width, height: height)
        let corner = width * 0.08
        let fold = width * 0.26

        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let outline = Self.pageOutline(page, corner: corner, fold: fold)

        // Body: the format's colour, a shade lighter at the top.
        context.saveGState()
        context.setShadow(
            offset: CGSize(width: 0, height: -width * 0.01),
            blur: width * 0.03, color: NSColor(white: 0, alpha: 0.25).cgColor)
        context.addPath(outline)
        context.setFillColor(color.cgColor)
        context.fillPath()
        context.restoreGState()

        context.saveGState()
        context.addPath(outline)
        context.clip()
        let top = color.blended(withFraction: 0.22, of: .white) ?? color
        let bottom = color.blended(withFraction: 0.12, of: .black) ?? color
        if let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [top.cgColor, bottom.cgColor] as CFArray,
            locations: [0, 1])
        {
            context.drawLinearGradient(
                gradient, start: CGPoint(x: page.midX, y: page.maxY),
                end: CGPoint(x: page.midX, y: page.minY), options: [])
        }

        // A zip down from the top edge, the one thing every archive shares.
        // Left off list-view sizes, where it is only noise.
        if width >= 40 { drawZip(in: context, page: page) }
        context.restoreGState()

        // The turned-down corner.
        let flap = CGMutablePath()
        flap.move(to: CGPoint(x: page.maxX - fold, y: page.maxY))
        flap.addLine(to: CGPoint(x: page.maxX - fold, y: page.maxY - fold + corner))
        flap.addQuadCurve(
            to: CGPoint(x: page.maxX - fold + corner, y: page.maxY - fold),
            control: CGPoint(x: page.maxX - fold, y: page.maxY - fold))
        flap.addLine(to: CGPoint(x: page.maxX, y: page.maxY - fold))
        flap.closeSubpath()
        context.addPath(flap)
        context.setFillColor((color.blended(withFraction: 0.5, of: .white) ?? color).cgColor)
        context.fillPath()

        context.addPath(outline)
        context.setStrokeColor(NSColor(white: 0, alpha: 0.15).cgColor)
        context.setLineWidth(max(0.5, width / 200))
        context.strokePath()

        drawLabel(in: page)
    }

    private func drawZip(in context: CGContext, page: CGRect) {
        let width = page.width
        let height = page.height
        let tooth = width * 0.055
        let zipX = page.minX + width * 0.38
        var y = page.maxY - tooth * 0.6
        var left = true
        context.setFillColor(NSColor(white: 1, alpha: 0.42).cgColor)
        while y > page.maxY - height * 0.36 {
            let rect = CGRect(
                x: left ? zipX - tooth : zipX, y: y - tooth * 0.7,
                width: tooth, height: tooth * 0.7)
            context.addPath(
                CGPath(
                    roundedRect: rect, cornerWidth: tooth * 0.2,
                    cornerHeight: tooth * 0.2, transform: nil))
            context.fillPath()
            y -= tooth * 0.95
            left.toggle()
        }
        let pull = CGRect(
            x: zipX - tooth * 0.75, y: y - tooth * 1.9,
            width: tooth * 1.5, height: tooth * 2.1)
        context.setFillColor(NSColor(white: 1, alpha: 0.6).cgColor)
        context.addPath(
            CGPath(
                roundedRect: pull, cornerWidth: tooth * 0.5,
                cornerHeight: tooth * 0.5, transform: nil))
        context.fillPath()
    }

    /// The name, as large as fits across the lower half of the page.
    private func drawLabel(in page: CGRect) {
        let available = page.width * 0.8
        var size = page.width * 0.3
        var text: NSAttributedString
        var measured: CGSize = .zero
        repeat {
            text = NSAttributedString(
                string: label,
                attributes: [
                    .font: Self.labelFont(size: size),
                    .foregroundColor: NSColor.white,
                    .kern: size * 0.02,
                ])
            // Measured once per step and reused for the final placement,
            // instead of measuring the accepted text a second time.
            measured = text.size()
            size *= 0.92
        } while measured.width > available && size > 3
        let band = CGRect(
            x: page.minX, y: page.minY + page.height * 0.12,
            width: page.width, height: page.height * 0.36)
        text.draw(
            at: CGPoint(
                x: band.midX - measured.width / 2,
                y: band.midY - measured.height / 2))
    }

    private static func labelFont(size: CGFloat) -> NSFont {
        // Keyed by the size's bit pattern, so the sizes the sizing loop
        // steps through at a given icon size hit exactly, with no rounding.
        let key = NSNumber(value: UInt64(size.bitPattern))
        if let cached = Self.fontCache.object(forKey: key) {
            return cached
        }
        let base = NSFont.systemFont(ofSize: size, weight: .heavy)
        guard let rounded = base.fontDescriptor.withDesign(.rounded) else {
            Self.fontCache.setObject(base, forKey: key)
            return base
        }
        let font = NSFont(descriptor: rounded, size: size) ?? base
        Self.fontCache.setObject(font, forKey: key)
        return font
    }

    /// Rounded on three corners, cut across the top right.
    private static func pageOutline(_ page: CGRect, corner: CGFloat, fold: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: page.minX + corner, y: page.minY))
        path.addArc(
            tangent1End: CGPoint(x: page.maxX, y: page.minY),
            tangent2End: CGPoint(x: page.maxX, y: page.maxY), radius: corner)
        path.addLine(to: CGPoint(x: page.maxX, y: page.maxY - fold))
        path.addLine(to: CGPoint(x: page.maxX - fold, y: page.maxY))
        path.addArc(
            tangent1End: CGPoint(x: page.minX, y: page.maxY),
            tangent2End: CGPoint(x: page.minX, y: page.minY), radius: corner)
        path.addArc(
            tangent1End: CGPoint(x: page.minX, y: page.minY),
            tangent2End: CGPoint(x: page.maxX, y: page.minY), radius: corner)
        path.closeSubpath()
        return path
    }
}
