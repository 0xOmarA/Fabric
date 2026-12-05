package import AppKit

/// The template glyphs of the rail's Create menu's tiles that no Slack glyph of the frame already draws, each 16 pt of
/// ink with Slack's 1.5 pt round strokes: Slack's hash, measured on 2x captures of the reference Slack's Create menu
/// (2026-12-05), and the space's grid and the public rooms' globe drawn to match it.
///
/// ```swift
/// item.image = CreateMenuSymbols.image(.hash)
/// ```
package enum CreateMenuSymbols {
    /// One of the glyphs.
    package enum Symbol: Sendable, CaseIterable {
        /// Slack's Channel glyph: two posts leaning forward, crossed by two bars shifted along their lean.
        case hash
        /// A space: four rounded squares in a square.
        case grid
        /// The public rooms: a circle, its meridian and its equator.
        case globe
    }

    /// The ink's side.
    package static let side: CGFloat = 16
    /// The stroke.
    private static let stroke: CGFloat = 1.5

    /// The glyph as a template image; the tile tints it.
    package static func image(_ symbol: Symbol) -> NSImage {
        let image = NSImage(size: CGSize(width: side, height: side), flipped: true) { _ in
            // Opaque: a template keeps only the coverage, and `labelColor`'s 85% would grey every stroke.
            NSColor.black.setStroke()
            let path = path(symbol)
            path.lineWidth = stroke
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    /// The strokes' centres of `symbol`, in its flipped 16 pt canvas.
    private static func path(_ symbol: Symbol) -> NSBezierPath {
        let path = NSBezierPath()
        switch symbol {
        case .hash:
            for (top, foot) in [(CGPoint(x: 7.05, y: 0.75), CGPoint(x: 4.45, y: 15.25)), (CGPoint(x: 11.85, y: 0.75), CGPoint(x: 9.25, y: 15.25))] {
                path.move(to: top)
                path.line(to: foot)
            }
            for (start, end) in [(CGPoint(x: 1.75, y: 4.75), CGPoint(x: 15.25, y: 4.75)), (CGPoint(x: 0.75, y: 11.75), CGPoint(x: 14.25, y: 11.75))] {
                path.move(to: start)
                path.line(to: end)
            }
        case .grid:
            for x in [0.75, 9.75] as [CGFloat] {
                for y in [0.75, 9.75] as [CGFloat] {
                    path.appendRoundedRect(CGRect(x: x, y: y, width: 5.5, height: 5.5), xRadius: 1.5, yRadius: 1.5)
                }
            }
        case .globe:
            let inset = stroke / 2
            path.appendOval(in: CGRect(x: inset, y: inset, width: side - stroke, height: side - stroke))
            path.appendOval(in: CGRect(x: side / 2 - 3, y: inset, width: 6, height: side - stroke))
            path.move(to: CGPoint(x: inset, y: side / 2))
            path.line(to: CGPoint(x: side - inset, y: side / 2))
        }
        return path
    }
}
