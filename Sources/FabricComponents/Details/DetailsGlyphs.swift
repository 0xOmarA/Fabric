package import AppKit

/// Intrinsic sizes of the template artwork used by Details and profiles (DESIGN §3.13).
nonisolated package enum DetailsGlyphMetrics {
    /// A small filled lock in a text value.
    package static let valueLock: CGFloat = 12
    /// The clear space after the value lock's ink, before the first letter's half-point side bearing.
    package static let valueLockClearance: CGFloat = 4.5
    /// The status clock in the preview card.
    package static let cardClock: CGFloat = 18
    /// The outline Message glyph.
    package static let messageSide: CGFloat = 14
    /// The three-dot overflow tile.
    package static let overflowSide: CGFloat = 16
    /// The diameter of one overflow dot.
    package static let overflowDot: CGFloat = 3.5
    /// Space between overflow dots.
    package static let overflowGap: CGFloat = 2.5
}

/// The few glyphs of the details that SF Symbols has no form of, drawn as template images in Slack's shapes, as the
/// typing dots are drawn (DESIGN.md 2.8): the private room's filled padlock at the join-rule positions of the details'
/// title and Name value, the vertical ⋮ of the profile's overflow, and the outline person with a plain plus of Add
/// People. Each takes its ink from the view that shows it (`contentTintColor`, or the text colour of an attachment's
/// run).
@MainActor
package enum DetailsGlyphs {
    /// Puts a clock in a decorative native slot. The host supplies ink from its text role.
    package static func clockView(side: CGFloat) -> NSImageView {
        decorativeView(clock(side: side))
    }

    /// A native image slot read as part of its surrounding label.
    package static func decorativeView(_ image: NSImage?) -> NSImageView {
        let view = NSImageView()
        view.image = image
        view.setAccessibilityElement(false)
        view.cell?.setAccessibilityElement(false)
        return view
    }

    /// A filled padlock `height` pt tall and five sixths as wide, as Slack draws a private channel's lock: a solid body
    /// with rounded corners under a shackle stroked at an eighth of the height.
    package static func filledLock(height: CGFloat) -> NSImage {
        let width = (height * 5 / 6).rounded()
        let image = NSImage(size: CGSize(width: width, height: height), flipped: false) { rect in
            let stroke = max(height / 8, 1.5)
            let bodyHeight = rect.height * 0.58
            let body = NSBezierPath(roundedRect: CGRect(x: 0, y: 0, width: rect.width, height: bodyHeight), xRadius: stroke, yRadius: stroke)
            NSColor.black.setFill()
            body.fill()
            let shackleWidth = rect.width - 2 * (stroke + rect.width * 0.08)
            let left = (rect.width - shackleWidth) / 2
            let radius = shackleWidth / 2
            let top = rect.height - stroke / 2
            let shackle = NSBezierPath()
            shackle.lineWidth = stroke
            shackle.move(to: CGPoint(x: left, y: bodyHeight - stroke))
            shackle.line(to: CGPoint(x: left, y: top - radius))
            shackle.appendArc(withCenter: CGPoint(x: left + radius, y: top - radius), radius: radius, startAngle: 180, endAngle: 0, clockwise: true)
            shackle.line(to: CGPoint(x: left + shackleWidth, y: bodyHeight - stroke))
            NSColor.black.setStroke()
            shackle.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Slack's vertical overflow ⋮: three `dot` pt dots `gap` pt apart in a `side` pt square.
    package static func verticalEllipsis(side: CGFloat = DetailsGlyphMetrics.overflowSide, dot: CGFloat = DetailsGlyphMetrics.overflowDot, gap: CGFloat = DetailsGlyphMetrics.overflowGap) -> NSImage {
        let image = NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            let column = dot * 3 + gap * 2
            var y = (rect.height - column) / 2
            NSColor.black.setFill()
            for _ in 0..<3 {
                NSBezierPath(ovalIn: CGRect(x: (rect.width - dot) / 2, y: y, width: dot, height: dot)).fill()
                y += dot + gap
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Slack's Message glyph, `side` pt square, as its profile pane draws it (`people/027`): a round speech bubble whose
    /// tail is the square bottom trailing corner, stroked at a ninth of the side.
    package static func roundBubble(side: CGFloat = DetailsGlyphMetrics.messageSide) -> NSImage {
        let image = NSImage(size: CGSize(width: side, height: side), flipped: true) { _ in
            let line = side / 9.3
            let radius = side / 2 - line / 2
            let centre = CGPoint(x: side / 2, y: side / 2)
            let bubble = NSBezierPath()
            bubble.lineWidth = line
            bubble.lineJoinStyle = .round
            bubble.move(to: CGPoint(x: centre.x + radius, y: centre.y))
            bubble.appendArc(withCenter: centre, radius: radius, startAngle: 0, endAngle: 90, clockwise: true)
            bubble.line(to: CGPoint(x: centre.x + radius, y: centre.y + radius))
            bubble.close()
            NSColor.black.setStroke()
            bubble.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Slack's local-time clock, `side` pt square, as its profile card and pane draw it (`people/022`, `people/024`): a ring
    /// stroked at a tenth of the side, its hands at three o'clock, the hour hand along the radius to the right and the
    /// minute hand up, with round ends.
    package static func clock(side: CGFloat = DetailsGlyphMetrics.cardClock) -> NSImage {
        let image = NSImage(size: CGSize(width: side, height: side), flipped: true) { _ in
            let ring = side * 0.097
            let centre = CGPoint(x: side / 2, y: side / 2)
            NSColor.black.setStroke()
            let face = NSBezierPath(ovalIn: CGRect(x: ring / 2, y: ring / 2, width: side - ring, height: side - ring))
            face.lineWidth = ring
            face.stroke()
            let hands = NSBezierPath()
            hands.lineWidth = side / 12
            hands.lineCapStyle = .round
            hands.lineJoinStyle = .round
            hands.move(to: CGPoint(x: centre.x, y: centre.y - side * 0.264))
            hands.line(to: centre)
            hands.line(to: CGPoint(x: centre.x + side * 0.25, y: centre.y))
            hands.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }
}
