package import AppKit

/// Paints the rich message body from rectangles and shaped lines supplied by the text engine (DESIGN C41).
@MainActor
package enum MessageBodyInk {
    /// The corner shared by inline text plates and image placeholders.
    private static let inlineRadius: CGFloat = 3
    /// The corner radius of a hidden spoiler's mask.
    package static let spoilerRadius: CGFloat = 4
    /// The corner of a preformatted block.
    private static let codeRadius: CGFloat = 4
    /// The inside edge of a preformatted block.
    private static let codeEdge: CGFloat = 1
    /// Space for shaped glyphs that overhang either end of an ink lane.
    private static let glyphOverhang: CGFloat = 100

    /// The beginning of a stretch which uses one ink. Positions are relative to the baseline origin.
    package struct Segment {
        /// The point where this stretch starts.
        package let start: CGFloat
        /// The resolved ink for both text and its underline.
        package let colour: CGColor

        /// A measured stretch of one text colour.
        package init(start: CGFloat, colour: CGColor) {
            self.start = start
            self.colour = colour
        }
    }

    /// A decoration that uses the text engine's existing rectangle.
    package enum Decoration {
        /// A selection, rule, or strikethrough.
        case plain
        /// A mention, spoiler, search match, or inline-image placeholder.
        case inlinePlate
        /// A native mention pill.
        case mention
        /// The leading rule alongside a quote.
        case quote
        /// A hidden spoiler: the row's opaque `surface`, then the mid-tone mask in the fill, rounded, so the words never
        /// show through and the mask never outshines the text around it (C-409).
        case spoiler(surface: NSColor)
        /// A preformatted block with an inside edge.
        case codeBlock(edge: NSColor)
        /// An inline code chip using the text engine's measured edge and radius.
        case inlineCode(edge: NSColor, width: CGFloat, radius: CGFloat)
        /// A filled circle filling the rectangle, a list's bullet.
        case disc
        /// A circle stroked inside the rectangle, a nested list's bullet.
        case ring(width: CGFloat)

        /// Paints the decoration without changing the text engine's reservation.
        package func draw(in frame: CGRect, fill: NSColor) {
            fill.setFill()
            switch self {
            case .plain:
                frame.fill()
            case .inlinePlate:
                NSBezierPath(roundedRect: frame, xRadius: MessageBodyInk.inlineRadius, yRadius: MessageBodyInk.inlineRadius).fill()
            case .mention:
                InlineMentionPill.fill(in: frame)
            case .spoiler(let surface):
                let plate = NSBezierPath(roundedRect: frame, xRadius: MessageBodyInk.spoilerRadius, yRadius: MessageBodyInk.spoilerRadius)
                surface.setFill()
                plate.fill()
                fill.setFill()
                plate.fill()
            case .quote:
                let radius = frame.width / 2
                NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).fill()
            case .codeBlock(let edge):
                paintEdge(edge, width: MessageBodyInk.codeEdge, radius: MessageBodyInk.codeRadius, in: frame)
            case .inlineCode(let edge, let width, let radius):
                InlineCodeChip.draw(in: frame, border: width, radius: radius, fill: fill, edge: edge)
            case .disc:
                NSBezierPath(ovalIn: frame).fill()
            case .ring(let width):
                let ring = NSBezierPath(ovalIn: frame.insetBy(dx: width / 2, dy: width / 2))
                ring.lineWidth = width
                fill.setStroke()
                ring.stroke()
            }
        }

        /// Follows the measured outline wholly within the text engine's reserved plate.
        private func paintEdge(_ edge: NSColor, width: CGFloat, radius: CGFloat, in frame: CGRect) {
            let half = width / 2
            let outline = NSBezierPath(roundedRect: frame.insetBy(dx: half, dy: half), xRadius: radius, yRadius: radius)
            outline.fill()
            edge.setStroke()
            outline.lineWidth = width
            outline.stroke()
        }
    }

    /// Paints each stretch of a shaped line within its ink lane. The first and last lanes keep glyph overhang.
    package static func draw(_ line: CTLine, baseline: CGPoint, segments: [Segment], fallback: CGColor, bounds: CGRect, in context: CGContext) {
        guard segments.count > 1 else {
            draw(line, baseline: baseline, colour: segments.first?.colour ?? fallback, clip: nil, in: context)
            return
        }
        let reach = bounds.width + glyphOverhang
        for (index, segment) in segments.enumerated() {
            let leading = index == 0 ? bounds.minX - reach : baseline.x + segment.start
            let trailing = index == segments.count - 1 ? bounds.maxX + reach : baseline.x + segments[index + 1].start
            let lane = CGRect(x: leading, y: bounds.minY - reach, width: max(trailing - leading, 0), height: bounds.height + 2 * reach)
            draw(line, baseline: baseline, colour: segment.colour, clip: lane, in: context)
        }
    }

    /// Core Text draws in its own coordinate direction, with an identity text matrix for accents and other marks.
    private static func draw(_ line: CTLine, baseline: CGPoint, colour: CGColor, clip: CGRect?, in context: CGContext) {
        context.saveGState()
        if let clip {
            context.clip(to: clip)
        }
        context.setFillColor(colour)
        context.setStrokeColor(colour)
        context.translateBy(x: baseline.x, y: baseline.y)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(line, context)
        context.restoreGState()
    }

    /// Gives uncoloured formula paths the same fill and stroke as the surrounding type.
    package static func drawMaths(with ink: CGColor, in context: CGContext, paint: () -> Void) {
        context.saveGState()
        context.setFillColor(ink)
        context.setStrokeColor(ink)
        paint()
        context.restoreGState()
    }

    /// Aspect-fits and centres an inline image inside its rounded placeholder.
    package static func drawInlineImage(_ image: CGImage, in slot: CGRect, context: CGContext) {
        guard image.width > 0, image.height > 0 else { return }
        let fit = min(slot.width / CGFloat(image.width), slot.height / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * fit, height: CGFloat(image.height) * fit)
        let frame = CGRect(x: slot.midX - size.width / 2, y: slot.midY - size.height / 2, width: size.width, height: size.height)
        context.saveGState()
        NSBezierPath(roundedRect: slot, xRadius: inlineRadius, yRadius: inlineRadius).addClip()
        context.translateBy(x: 0, y: frame.minY + frame.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: frame)
        context.restoreGState()
    }
}
