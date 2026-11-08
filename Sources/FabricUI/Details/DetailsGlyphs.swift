package import AppKit

/// The few glyphs of the details that SF Symbols has no form of, drawn as template images in Slack's shapes, as the
/// typing dots are drawn (DESIGN.md 2.8): the private room's filled padlock at the join-rule positions of the details'
/// title and Name value, the vertical ⋮ of the profile's overflow, and the outline person with a plain plus of Add
/// People. Each takes its ink from the view that shows it (`contentTintColor`, or the text colour of an attachment's
/// run).
@MainActor
package enum DetailsGlyphs {
    /// A filled padlock `height` pt tall and five sixths as wide, as Slack draws a private channel's lock: a solid body
    /// with rounded corners under a shackle stroked at an eighth of the height.
    package static func filledLock(height: CGFloat) -> NSImage {
        let width = (height * 5 / 6).rounded()
        let image = NSImage(size: CGSize(width: width, height: height), flipped: false) { rect in
            let stroke = max(height / 8, 1.5)
            let bodyHeight = rect.height * 0.58
            let body = NSBezierPath(roundedRect: CGRect(x: 0, y: 0, width: rect.width, height: bodyHeight), xRadius: stroke, yRadius: stroke)
            FabricColor.color(.bodyText).setFill()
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
            FabricColor.color(.bodyText).setStroke()
            shackle.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Slack's vertical overflow ⋮: three `dot` pt dots `gap` pt apart in a `side` pt square.
    package static func verticalEllipsis(side: CGFloat = 16, dot: CGFloat = 3.5, gap: CGFloat = 2.5) -> NSImage {
        let image = NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            let column = dot * 3 + gap * 2
            var y = (rect.height - column) / 2
            FabricColor.color(.bodyText).setFill()
            for _ in 0..<3 {
                NSBezierPath(ovalIn: CGRect(x: (rect.width - dot) / 2, y: y, width: dot, height: dot)).fill()
                y += dot + gap
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Slack's add-people glyph, 20 x 18 pt: the outline person (a round head over rounded shoulders) with a plain plus,
    /// no badge circle, at its lower trailing corner, every line 1.6 pt.
    package static func personPlus() -> NSImage {
        let image = NSImage(size: CGSize(width: 20, height: 18), flipped: false) { _ in
            drawPersonPlus()
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Strokes the add-people glyph's lines into the current context.
    private static func drawPersonPlus() {
        FabricColor.color(.bodyText).setStroke()
        let width: CGFloat = 1.6
        let head = NSBezierPath(ovalIn: CGRect(x: 3.6, y: 9.4, width: 7, height: 7))
        head.lineWidth = width
        head.stroke()
        let shoulders = NSBezierPath()
        shoulders.lineWidth = width
        shoulders.lineCapStyle = .round
        shoulders.move(to: CGPoint(x: 0.8, y: 1.2))
        shoulders.curve(to: CGPoint(x: 7.1, y: 7.6), controlPoint1: CGPoint(x: 0.8, y: 5.2), controlPoint2: CGPoint(x: 3.4, y: 7.6))
        shoulders.curve(to: CGPoint(x: 11.6, y: 6.2), controlPoint1: CGPoint(x: 8.9, y: 7.6), controlPoint2: CGPoint(x: 10.4, y: 7.1))
        shoulders.move(to: CGPoint(x: 0.8, y: 1.2))
        shoulders.line(to: CGPoint(x: 10.6, y: 1.2))
        shoulders.stroke()
        let plus = NSBezierPath()
        plus.lineWidth = width
        plus.lineCapStyle = .round
        plus.move(to: CGPoint(x: 15.8, y: 1.4))
        plus.line(to: CGPoint(x: 15.8, y: 8.6))
        plus.move(to: CGPoint(x: 12.2, y: 5))
        plus.line(to: CGPoint(x: 19.4, y: 5))
        plus.stroke()
    }
}
