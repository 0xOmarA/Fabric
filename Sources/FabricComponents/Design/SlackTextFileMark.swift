package import AppKit

/// The slab "T" Slack draws on a plain-text file's tile, as rounded bars on the tile's canvas.
nonisolated package enum SlackTextFileMark {
    /// The canvas the bars are measured on.
    private static let canvas: CGFloat = 36
    /// The top bar, its two drop serifs, the stem and the foot, with their corner radii, in the canvas's top-down coordinates.
    private static let bars: [(rect: CGRect, radius: CGFloat)] = [
        (CGRect(x: 13, y: 13, width: 10, height: 2), 1),
        (CGRect(x: 13, y: 13, width: 2, height: 4), 1),
        (CGRect(x: 21, y: 13, width: 2, height: 4), 1),
        (CGRect(x: 17, y: 14, width: 2, height: 8), 0),
        (CGRect(x: 15, y: 21, width: 6, height: 2), 1),
    ]

    /// The mark as a template image `side` points square, filling the tile it is drawn over.
    package static func image(side: CGFloat) -> NSImage {
        let image = NSImage(size: CGSize(width: side, height: side), flipped: true) { _ in
            let scale = side / canvas
            NSColor.black.setFill()
            for bar in bars {
                let rect = CGRect(x: bar.rect.minX * scale, y: bar.rect.minY * scale, width: bar.rect.width * scale, height: bar.rect.height * scale)
                NSBezierPath(roundedRect: rect, xRadius: bar.radius * scale, yRadius: bar.radius * scale).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
