package import AppKit

/// The call surfaces' glyphs that SF Symbols draws differently from Slack, drawn as vectors to Slack's huddle captures:
/// the outlined headphones with hollow cups (Slack's huddle glyph, `SlackGlyph.headphones` at the surface's size), the
/// size button's rounded rectangle with two filled wedges, the screen share's hollow monitor on a thin stem, and the
/// docked bar's pop-out with its hatched back square. Each is a template image exactly its ink's size, so a view that
/// centres it centres the ink and its tint colours it.
///
/// ```swift
/// button.image = CallGlyph.headphones(width: 13, label: "")
/// ```
@MainActor
package enum CallGlyph {
    /// Slack's headphones `width` wide, the band and the hollow cups outlined, `SlackGlyph.headphones` scaled to the
    /// width: 13 x 13.4 pt in the large window's title, 11 x 11.3 in the small window's, 20 x 20.6 on the docked bar.
    package static func headphones(width: CGFloat, label: String = "") -> NSImage {
        let glyph = SlackGlyph.headphones
        let size = CGSize(width: width, height: (glyph.size.height * width / glyph.size.width).rounded(toHalf: ()))
        return template(size: size, label: label) { context, rect in
            glyph.draw(in: context, rect: rect)
        }
    }

    /// Which way the size button's wedges point.
    nonisolated package enum SizeWedges: Sendable, Equatable {
        /// Out to the corners: the small window's Show Large Window (`huddles/037`), 17 x 15 pt.
        case expand
        /// In to the centre: the large window's Show Small Window (`huddles/013`), 20 x 17.5 pt.
        case collapse

        /// The glyph's size.
        package var size: CGSize {
            switch self {
            case .expand: CGSize(width: 17, height: 15)
            case .collapse: CGSize(width: 20, height: 17.5)
            }
        }
    }

    /// The size button's glyph: a rounded rectangle outlined 1.5 pt, radius 3, holding two filled right-angled wedges at
    /// its top trailing and bottom leading corners, their right angles at the outer corners to expand and at the centre to
    /// collapse (`huddles/037`, `huddles/013`).
    package static func size(_ wedges: SizeWedges, label: String) -> NSImage {
        let size = wedges.size
        return template(size: size, label: label) { context, rect in
            let stroke: CGFloat = 1.5
            let frame = rect.insetBy(dx: stroke / 2, dy: stroke / 2)
            context.setLineWidth(stroke)
            context.addPath(rounded(frame, 3))
            context.strokePath()
            let wide: CGFloat = wedges == .expand ? 4.5 : 5
            let tall: CGFloat = wedges == .expand ? 3.5 : 4.5
            // y grows down: the top trailing wedge sits near the top, the bottom leading one near the bottom.
            let triangles: [[CGPoint]]
            switch wedges {
            case .expand:
                let top = CGPoint(x: rect.maxX - 3, y: rect.minY + 3)
                let bottom = CGPoint(x: rect.minX + 3, y: rect.maxY - 3)
                triangles = [
                    [top, CGPoint(x: top.x - wide, y: top.y), CGPoint(x: top.x, y: top.y + tall)],
                    [bottom, CGPoint(x: bottom.x + wide, y: bottom.y), CGPoint(x: bottom.x, y: bottom.y - tall)],
                ]
            case .collapse:
                let top = CGPoint(x: rect.midX + 1.5, y: rect.midY - 1.5)
                let bottom = CGPoint(x: rect.midX - 1, y: rect.midY + 2.5)
                triangles = [
                    [top, CGPoint(x: top.x + wide, y: top.y), CGPoint(x: top.x, y: top.y - tall)],
                    [bottom, CGPoint(x: bottom.x - wide, y: bottom.y), CGPoint(x: bottom.x, y: bottom.y + tall)],
                ]
            }
            for points in triangles {
                context.addLines(between: points)
                context.closePath()
            }
            context.fillPath()
        }
    }

    /// Slack's screen share glyph (`huddles/013`, `huddles/031`): a hollow monitor with 2 pt corners on a thin stem over a
    /// short base, `width` wide: 20 x 19 pt in the large window, 18 x 16 pt in the small one.
    package static func screen(width: CGFloat, label: String) -> NSImage {
        let large = width >= 20
        let size = large ? CGSize(width: 20, height: 19) : CGSize(width: 18, height: 16)
        return template(size: size, label: label) { context, rect in
            let stroke: CGFloat = large ? 2 : 1.75
            let screenHeight: CGFloat = large ? 14 : 12
            let screen = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: screenHeight).insetBy(dx: stroke / 2, dy: stroke / 2)
            context.setLineWidth(stroke)
            context.addPath(rounded(screen, 2))
            context.strokePath()
            let stemWidth: CGFloat = 2
            let baseHeight: CGFloat = 2
            let baseWidth: CGFloat = large ? 14 : 12
            context.fill(CGRect(x: rect.midX - stemWidth / 2, y: rect.minY + screenHeight, width: stemWidth, height: rect.height - screenHeight - baseHeight))
            context.addPath(rounded(CGRect(x: rect.midX - baseWidth / 2, y: rect.maxY - baseHeight, width: baseWidth, height: baseHeight), 1))
            context.fillPath()
        }
    }

    /// Slack's pop-out (`huddles/038`, Show Call Window): a rounded square holding an arrow up and forward in front of a
    /// second square down and leading of it, the back square's visible part hatched with diagonal lines, `side` across.
    package static func popOut(side: CGFloat, label: String) -> NSImage {
        template(size: CGSize(width: side, height: side), label: label) { context, rect in
            let stroke: CGFloat = 1.5
            let square = (side * 0.72).rounded()
            let back = CGRect(x: rect.minX, y: rect.maxY - square, width: square, height: square).insetBy(dx: stroke / 2, dy: stroke / 2)
            let front = CGRect(x: rect.maxX - square, y: rect.minY, width: square, height: square).insetBy(dx: stroke / 2, dy: stroke / 2)
            context.setLineWidth(stroke)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            // The back square's outline and its hatching, both cut away under the front square.
            context.saveGState()
            context.addRect(rect)
            context.addPath(rounded(front.insetBy(dx: -stroke, dy: -stroke), 4))
            context.clip(using: .evenOdd)
            context.addPath(rounded(back, 3))
            context.strokePath()
            context.addPath(rounded(back, 3))
            context.clip()
            context.setLineWidth(1)
            var x = back.minX - back.height
            while x < back.maxX {
                context.move(to: CGPoint(x: x, y: back.maxY))
                context.addLine(to: CGPoint(x: x + back.height, y: back.minY))
                x += 3
            }
            context.strokePath()
            context.restoreGState()
            context.setLineWidth(stroke)
            context.addPath(rounded(front, 3))
            context.strokePath()
            // The arrow: from the front square's bottom leading quarter up to its top trailing quarter, its head two strokes.
            let inset = square * 0.3
            let tip = CGPoint(x: front.maxX - inset, y: front.minY + inset)
            let tail = CGPoint(x: front.minX + inset, y: front.maxY - inset)
            let head = square * 0.28
            context.move(to: tail)
            context.addLine(to: tip)
            context.move(to: CGPoint(x: tip.x - head, y: tip.y))
            context.addLine(to: tip)
            context.addLine(to: CGPoint(x: tip.x, y: tip.y + head))
            context.strokePath()
        }
    }

    /// A path round `rect` with corners of `radius`.
    nonisolated private static func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.addRoundedRect(in: rect, cornerWidth: radius, cornerHeight: radius)
        return path
    }

    /// A template image of `size` drawn by `draw` in a context whose y grows down, described to VoiceOver as `label`.
    private static func template(size: CGSize, label: String, draw: @escaping @Sendable (CGContext, CGRect) -> Void) -> NSImage {
        let image = NSImage(size: size, flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else {
                return false
            }
            context.saveGState()
            draw(context, rect)
            context.restoreGState()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = label
        return image
    }
}

/// Half-point rounding for the glyphs' sizes.
extension CGFloat {
    /// The value rounded to the nearest half point.
    fileprivate func rounded(toHalf: Void) -> CGFloat {
        (self * 2).rounded() / 2
    }
}
