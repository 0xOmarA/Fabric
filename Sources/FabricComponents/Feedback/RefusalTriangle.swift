package import AppKit

/// Slack's outline warning triangle, drawn as a vector to its measurements, before every field error and inline error
/// line of the app (DESIGN 3.22.2, C69): the sign-in pages' refusals and weather lines, `InlineNoticeView` and a
/// Settings field's entry error, so each draws the same 12 × 10 pt mark Slack's field error line draws. SF Symbols'
/// `exclamationmark.triangle` is taller for its width, so at Slack's 12 pt of width its ink stands 11 pt tall where
/// Slack's stands 10 (`states/030` at 2x: 24 × 20 px). The ink is 12 × 10 pt with no padding, so the image's frame is its
/// ink. The shape is the one that fits Slack's 2x pixels best by least squares: a 1.05 pt outline whose outer corners
/// are rounded at 1.55 pt, the mark's 1 pt stem from 3 to 6 pt down and its 1.3 pt dot centred 7.4 pt down, both on the
/// centre line. A template image, so it takes its colour from the view's tint.
nonisolated package enum RefusalTriangle {
    /// The ink's size, which is the image's.
    package static let size = CGSize(width: 12, height: 10)
    /// The outline's width.
    static let stroke: CGFloat = 1.05
    /// The outline's centre line: the corners of the triangle it rounds (the outer edge's sharp triangle taken in by
    /// half the stroke), and the radius it rounds them at (the outer edge's 1.55 pt less half the stroke).
    static let centreLine = (
        apex: CGPoint(x: 6, y: -0.341), leading: CGPoint(x: -0.331, y: 9.475), trailing: CGPoint(x: 12.331, y: 9.475), radius: CGFloat(1.025)
    )

    /// The triangle as a template image with no accessibility description: the sentence beside it says what it means.
    @MainActor
    package static func image() -> NSImage {
        let image = NSImage(size: size, flipped: true) { @Sendable _ in
            guard let context = NSGraphicsContext.current?.cgContext else {
                return false
            }
            draw(in: context)
            return true
        }
        image.isTemplate = true
        return image
    }

    /// The native warning mark with the caller's tint, spoken through the adjoining notice.
    @MainActor
    package static func view(tinted ink: NSColor) -> NSImageView {
        let glyph = NSImageView()
        glyph.image = image()
        glyph.imageScaling = .scaleNone
        glyph.contentTintColor = ink
        glyph.setAccessibilityElement(false)
        glyph.cell?.setAccessibilityElement(false)
        return glyph
    }

    /// Draws the triangle into `context`, whose y grows down, at its own size from the origin, in the context's fill and
    /// stroke colour.
    static func draw(in context: CGContext) {
        let line = centreLine
        let outline = CGMutablePath()
        outline.move(to: CGPoint(x: size.width / 2, y: line.leading.y))
        outline.addArc(tangent1End: line.trailing, tangent2End: line.apex, radius: line.radius)
        outline.addArc(tangent1End: line.apex, tangent2End: line.leading, radius: line.radius)
        outline.addArc(tangent1End: line.leading, tangent2End: line.trailing, radius: line.radius)
        outline.closeSubpath()
        context.setLineWidth(stroke)
        context.addPath(outline)
        context.strokePath()
        context.setLineWidth(1)
        context.setLineCap(.round)
        context.move(to: CGPoint(x: size.width / 2, y: 3.5))
        context.addLine(to: CGPoint(x: size.width / 2, y: 5.5))
        context.strokePath()
        context.fillEllipse(in: CGRect(x: size.width / 2 - 0.65, y: 7.4 - 0.65, width: 1.3, height: 1.3))
    }
}
