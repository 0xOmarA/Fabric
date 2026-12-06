package import AppKit

/// The viewer's zoom slider as Slack's: a thin track and a round knob in Slack's highlight.
package final class MediaViewerSliderCell: NSSliderCell {
    /// The knob's side.
    private static let knobSide: CGFloat = 12
    /// The track's thickness.
    private static let trackHeight: CGFloat = 2
    /// The knob's fill.
    package var knobColour = NSColor(srgbRed: 29 / 255, green: 155 / 255, blue: 209 / 255, alpha: 1)
    /// The track's fill.
    package var trackColour = NSColor(srgbRed: 53 / 255, green: 55 / 255, blue: 59 / 255, alpha: 1)

    /// The track runs the slider's full width, centred.
    override package func barRect(flipped: Bool) -> NSRect {
        let bounds = unsafe controlView?.bounds ?? .zero
        return NSRect(x: bounds.minX, y: bounds.midY - Self.trackHeight / 2, width: bounds.width, height: Self.trackHeight)
    }

    /// The knob travels inside the track's ends.
    override package func knobRect(flipped: Bool) -> NSRect {
        let bounds = unsafe controlView?.bounds ?? .zero
        let span = maxValue - minValue
        let position = span > 0 ? CGFloat((doubleValue - minValue) / span) : 0
        let side = Self.knobSide
        return NSRect(x: bounds.minX + position * max(bounds.width - side, 0), y: bounds.midY - side / 2, width: side, height: side)
    }

    /// Draws the thin track.
    override package func drawBar(inside rect: NSRect, flipped: Bool) {
        trackColour.setFill()
        NSBezierPath(roundedRect: barRect(flipped: flipped), xRadius: Self.trackHeight / 2, yRadius: Self.trackHeight / 2).fill()
    }

    /// Draws the round knob.
    override package func drawKnob(_ knobRect: NSRect) {
        (isEnabled ? knobColour : knobColour.withAlphaComponent(0.5)).setFill()
        NSBezierPath(ovalIn: knobRect).fill()
    }
}
