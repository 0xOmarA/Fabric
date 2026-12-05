package import AppKit

/// The template art of the message box's Paragraph menu, as Slack draws it, measured on 16x renders of the reference
/// Slack's composer (2026-12-05): the formatting bar's cell, a pilcrow and a chevron, and the menu's glyphs, a pilcrow
/// for Paragraph and an H with a small 1, 2 or 3 for the headings. Every stroke has round ends and joins.
///
/// ```swift
/// cell.image = ComposerParagraphSymbols.image(.cell)
/// ```
package enum ComposerParagraphSymbols {
    /// One of the glyphs.
    package enum Symbol: Sendable, CaseIterable {
        /// The bar's cell: Slack's 18 pt pilcrow and 20 pt chevron where its 44 x 28 pt button draws them, in a 32 x 16 pt
        /// canvas that the cell centres.
        case cell
        /// Paragraph, a pilcrow in a 20 pt canvas.
        case paragraph
        /// Big heading: an H and a small 1, in a 20 pt canvas.
        case heading1
        /// Medium heading: an H and a small 2.
        case heading2
        /// Small heading: an H and a small 3.
        case heading3
    }

    /// The menu glyphs' canvas.
    private static let menuSide: CGFloat = 20
    /// The menu glyphs' stroke.
    private static let menuStroke: CGFloat = 1.125
    /// The cell's canvas, centred in its 44 x 28 pt cell.
    package static let cellCanvas = CGSize(width: 32, height: 16)

    /// The glyph as a template image; the button or menu row tints it.
    package static func image(_ symbol: Symbol) -> NSImage {
        let size = symbol == .cell ? cellCanvas : CGSize(width: menuSide, height: menuSide)
        let image = NSImage(size: size, flipped: true) { _ in
            // Opaque: a template keeps only the coverage, and `labelColor`'s 85% would grey every stroke.
            NSColor.black.setStroke()
            draw(symbol)
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Draws `symbol` in its flipped canvas.
    private static func draw(_ symbol: Symbol) {
        switch symbol {
        case .cell:
            // Slack's 18 pt pilcrow 4 pt in and 5 pt down its button, and its 20 pt chevron 20 pt in and 4 pt down, each
            // moved by the canvas's 6 pt inset in the cell.
            stroke(pilcrow(stems: (5.22, 9.72), top: 1.03, barEnd: 13.08, foot: 14.95, bowl: CGPoint(x: 4.49, y: 4.59), radius: 3.56), width: 1.35)
            let chevron = NSBezierPath()
            chevron.move(to: CGPoint(x: 20.25, y: 6))
            chevron.line(to: CGPoint(x: 24, y: 9.75))
            chevron.line(to: CGPoint(x: 27.75, y: 6))
            stroke(chevron, width: 1.5)
        case .paragraph:
            stroke(pilcrow(stems: (8.5, 12.25), top: 4.75, barEnd: 15.06, foot: 16.44, bowl: CGPoint(x: 7.57, y: 7.375), radius: 2.625), width: menuStroke)
        case .heading1:
            let path = letterH()
            path.move(to: CGPoint(x: 12.95, y: 10.9))
            path.line(to: CGPoint(x: 15.03, y: 9.44))
            path.line(to: CGPoint(x: 15.03, y: 15.63))
            stroke(path, width: menuStroke)
        case .heading2:
            let path = letterH()
            path.move(to: CGPoint(x: 12.44, y: 11.25))
            path.appendArc(withCenter: CGPoint(x: 14.06, y: 11.25), radius: 1.625, startAngle: 180, endAngle: 360, clockwise: false)
            path.curve(to: CGPoint(x: 12.44, y: 15.63), controlPoint1: CGPoint(x: 15.69, y: 12.9), controlPoint2: CGPoint(x: 13.6, y: 14.2))
            path.line(to: CGPoint(x: 15.69, y: 15.63))
            stroke(path, width: menuStroke)
        case .heading3:
            let path = letterH()
            path.move(to: CGPoint(x: 12.25, y: 9.63))
            path.line(to: CGPoint(x: 15.75, y: 9.63))
            path.line(to: CGPoint(x: 13.4, y: 12.1))
            path.line(to: CGPoint(x: 13.85, y: 12.1))
            path.appendArc(withCenter: CGPoint(x: 13.85, y: 13.83), radius: 1.73, startAngle: 270, endAngle: 525, clockwise: false)
            stroke(path, width: menuStroke)
        }
    }

    /// A pilcrow on its strokes' centres: a bar along `top` from the bowl to `barEnd`, two stems from it down to `foot`, and
    /// the bowl, a half circle of `radius` about `bowl` on the leading side, from the bar round to a short line into the
    /// first stem.
    private static func pilcrow(stems: (CGFloat, CGFloat), top: CGFloat, barEnd: CGFloat, foot: CGFloat, bowl: CGPoint, radius: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: CGPoint(x: stems.0, y: bowl.y + radius))
        path.line(to: CGPoint(x: bowl.x, y: bowl.y + radius))
        // In the flipped canvas the angles grow clockwise: from the bowl's foot round its leading side to its top.
        path.appendArc(withCenter: bowl, radius: radius, startAngle: 90, endAngle: 270, clockwise: false)
        path.line(to: CGPoint(x: barEnd, y: top))
        for x in [stems.0, stems.1] {
            path.move(to: CGPoint(x: x, y: top))
            path.line(to: CGPoint(x: x, y: foot))
        }
        return path
    }

    /// The headings' H: two stems from 5.5 to 15.63 pt down, 4.19 and 9.97 pt in, and the bar between them at 10.56.
    private static func letterH() -> NSBezierPath {
        let path = NSBezierPath()
        for x in [4.19, 9.97] as [CGFloat] {
            path.move(to: CGPoint(x: x, y: 5.5))
            path.line(to: CGPoint(x: x, y: 15.63))
        }
        path.move(to: CGPoint(x: 4.19, y: 10.56))
        path.line(to: CGPoint(x: 9.97, y: 10.56))
        return path
    }

    /// Strokes `path` `width` wide with round ends and joins.
    private static func stroke(_ path: NSBezierPath, width: CGFloat) {
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }
}
