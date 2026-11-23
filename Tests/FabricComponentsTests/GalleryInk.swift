import AppKit

/// Reads what one view draws by itself, without its ancestors' fills, so a gallery test can check visible text.
@MainActor
enum GalleryInk {
    /// The view's own drawing at its current size, or nil when the view has no area.
    private static func drawing(of view: NSView) -> NSBitmapImageRep? {
        guard view.bounds.width >= 1, view.bounds.height >= 1,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    /// Whether the pixel at a column and row holds visible ink.
    private static func inked(_ rep: NSBitmapImageRep, x: Int, y: Int) -> Bool {
        (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3
    }

    /// Separate horizontal bands of ink, such as the lines of a wrapped label; zero for a view that draws nothing.
    static func bands(of view: NSView) -> Int {
        guard let rep = drawing(of: view) else { return 0 }
        var count = 0
        var inBand = false
        for y in 0..<rep.pixelsHigh {
            let row = (0..<rep.pixelsWide).contains { inked(rep, x: $0, y: y) }
            if row && !inBand { count += 1 }
            inBand = row
        }
        return count
    }

    /// Pixels inside a rectangle of a gallery bitmap, in the drawn view's coordinates, whose colour differs from the pixel
    /// at its leading middle, such as the title drawn on a button's fill.
    static func contrastingPixels(in bitmap: NSBitmapImageRep, rect: CGRect, of view: NSView) -> Int {
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        let top = view.isFlipped ? rect.minY : view.bounds.height - rect.maxY
        let x0 = Int((rect.minX * scale).rounded()), x1 = Int((rect.maxX * scale).rounded())
        let y0 = Int((top * scale).rounded()), y1 = Int(((top + rect.height) * scale).rounded())
        guard x1 > x0 + 2, y1 > y0, let base = bitmap.colorAt(x: x0 + 1, y: (y0 + y1) / 2)?.usingColorSpace(.sRGB) else { return 0 }
        var count = 0
        for y in y0..<y1 {
            for x in x0..<x1 {
                guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let distance = max(abs(pixel.redComponent - base.redComponent), abs(pixel.greenComponent - base.greenComponent),
                                   abs(pixel.blueComponent - base.blueComponent))
                if distance > 0.25 { count += 1 }
            }
        }
        return count
    }

    /// The distance in points from the view's left edge to its rightmost inked column; zero when nothing is drawn.
    static func trailingExtent(of view: NSView) -> CGFloat {
        guard let rep = drawing(of: view) else { return 0 }
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        for x in stride(from: rep.pixelsWide - 1, through: 0, by: -1)
            where (0..<rep.pixelsHigh).contains(where: { inked(rep, x: x, y: $0) }) {
            return CGFloat(x + 1) / scale
        }
        return 0
    }

    /// The top and bottom of everything the view and its subviews draw, in points from the view's top edge.
    static func verticalExtent(of view: NSView) -> (top: CGFloat, bottom: CGFloat)? {
        guard let rep = drawing(of: view) else { return nil }
        let scale = CGFloat(rep.pixelsHigh) / view.bounds.height
        let rows = (0..<rep.pixelsHigh).filter { y in (0..<rep.pixelsWide).contains { inked(rep, x: $0, y: y) } }
        guard let first = rows.first, let last = rows.last else { return nil }
        return (CGFloat(first) / scale, CGFloat(last + 1) / scale)
    }
}
