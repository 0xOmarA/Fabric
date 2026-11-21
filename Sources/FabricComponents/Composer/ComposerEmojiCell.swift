package import AppKit

/// The picker cell uses independent pointer and keyboard decorations, so the origin of the next activation is visible.
package enum ComposerEmojiCell {
    /// The lilac hover face keeps a one-point horizontal gutter.
    private static let pointerInset: CGFloat = 1
    /// The face and focus outline share the measured corner radius.
    private static let radius: CGFloat = 8
    /// The keyboard focus outline has two points of contrast.
    private static let focusWidth: CGFloat = 2
    /// The section heading aligns with the grid's first glyph.
    private static let headingInset = CGPoint(x: 2, y: 8)

    /// Places one section label before the grid's emoji.
    package static func drawHeading(_ title: String, in frame: CGRect, font: NSFont, ink: NSColor) {
        let text = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: ink])
        text.draw(at: CGPoint(x: frame.minX + headingInset.x, y: frame.minY + headingInset.y))
    }

    /// Draws a Unicode glyph with the same plate used by custom and sticker pictures.
    package static func drawGlyph(
        _ glyph: String, font: NSFont, in frame: CGRect, state: InteractionState, hoverInk: NSColor, pressInk: NSColor, focusInk: NSColor
    ) {
        draw(NSAttributedString(string: glyph, attributes: [.font: font]), in: frame, state: state, hoverInk: hoverInk, pressInk: pressInk, focusInk: focusInk)
    }

    /// Draws the glyph, pointer plate and keyboard outline independently within the measured cell.
    package static func draw(
        _ glyph: NSAttributedString, in frame: CGRect, state: InteractionState, hoverInk: NSColor, pressInk: NSColor, focusInk: NSColor
    ) {
        drawPlate(in: frame, state: state, hoverInk: hoverInk, pressInk: pressInk, focusInk: focusInk)
        let size = glyph.size()
        glyph.draw(at: CGPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
    }

    /// The same pointer and focus geometry serves image-based stickers.
    package static func drawPlate(in frame: CGRect, state: InteractionState, hoverInk: NSColor, pressInk: NSColor, focusInk: NSColor) {
        let plate = frame.insetBy(dx: pointerInset, dy: 0)
        if state.isEnabled && (state.isHovered || state.isPressed) {
            (state.isPressed ? pressInk : hoverInk).setFill()
            NSBezierPath(roundedRect: plate, xRadius: radius, yRadius: radius).fill()
        }
        if state.drawsFocus {
            let outline = NSBezierPath(
                roundedRect: plate.insetBy(dx: focusWidth / 2, dy: focusWidth / 2), xRadius: radius - focusWidth / 2, yRadius: radius - focusWidth / 2)
            outline.lineWidth = focusWidth
            focusInk.setStroke()
            outline.stroke()
        }
    }
}
