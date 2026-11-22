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
