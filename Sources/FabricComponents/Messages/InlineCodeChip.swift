package import AppKit

/// Paints an inline-code fragment in the same rectangle its text engine measured (DESIGN C41).
package enum InlineCodeChip {
    /// Keeps the full stroke within a fragment, including one clipped at the text column's edge.
    package static func draw(in fragment: CGRect, border: CGFloat, radius: CGFloat, fill: NSColor, edge: NSColor) {
        guard fragment.width > border, fragment.height > border else { return }
        let inset = border / 2
        let chip = NSBezierPath(roundedRect: fragment.insetBy(dx: inset, dy: inset), xRadius: radius, yRadius: radius)
        fill.setFill()
        chip.fill()
        edge.setStroke()
        chip.lineWidth = border
        chip.stroke()
    }
}
