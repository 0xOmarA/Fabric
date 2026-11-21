package import AppKit

/// Fits a loaded pack image in its slot without stretching or cropping it.
package final class ComposerPackImageView: NSView {
    /// The image, nil while it loads.
    package var image: CGImage? {
        didSet { needsDisplay = true }
    }
    /// The corner radius.
    package var radius: CGFloat = 0 {
        didSet { needsDisplay = true }
    }

    /// Drawn as AppKit draws.
    override package var isFlipped: Bool {
        true
    }

    /// Draws the image fitted and centred.
    override package func draw(_ dirtyRect: NSRect) {
        guard let image, let graphics = NSGraphicsContext.current, image.width > 0, image.height > 0 else {
            return
        }
        let context = graphics.cgContext
        let scale = min(bounds.width / CGFloat(image.width), bounds.height / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        let rect = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        graphics.saveGraphicsState()
        if radius > 0 {
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()
        }
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height))
        graphics.restoreGraphicsState()
    }
}
