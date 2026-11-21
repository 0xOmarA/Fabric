package import AppKit

/// The measured picker cell draws the emoji and one pointer face.
package enum ComposerEmojiCell {
    /// The lilac hover face keeps a one-point horizontal gutter.
    private static let pointerInset: CGFloat = 1
    /// The face uses the measured corner radius.
    private static let radius: CGFloat = 8
    /// The section heading aligns with the grid's first glyph.
    private static let headingInset = CGPoint(x: 2, y: 8)

    /// Places one section label before the grid's emoji.
    package static func drawHeading(_ title: String, in frame: CGRect, font: NSFont, ink: NSColor) {
        let text = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: ink])
        text.draw(at: CGPoint(x: frame.minX + headingInset.x, y: frame.minY + headingInset.y))
    }

    /// Draws a Unicode glyph with the same plate used by custom and sticker pictures.
    package static func drawGlyph(
        _ glyph: String, font: NSFont, in frame: CGRect, state: InteractionState, hoverInk: NSColor, pressInk: NSColor
    ) {
        draw(NSAttributedString(string: glyph, attributes: [.font: font]), in: frame, state: state, hoverInk: hoverInk, pressInk: pressInk)
    }

    /// Draws the glyph and pointer plate inside the measured cell.
    package static func draw(
        _ glyph: NSAttributedString, in frame: CGRect, state: InteractionState, hoverInk: NSColor, pressInk: NSColor
    ) {
        drawPlate(in: frame, state: state, hoverInk: hoverInk, pressInk: pressInk)
        let size = glyph.size()
        glyph.draw(at: CGPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
    }

    /// The pointer state chooses the resting, hovered or held face.
    package static func drawPlate(in frame: CGRect, state: InteractionState, hoverInk: NSColor, pressInk: NSColor) {
        let plate = frame.insetBy(dx: pointerInset, dy: 0)
        if state.isEnabled && (state.isHovered || state.isPressed) {
            (state.isPressed ? pressInk : hoverInk).setFill()
            NSBezierPath(roundedRect: plate, xRadius: radius, yRadius: radius).fill()
        }
    }
}
