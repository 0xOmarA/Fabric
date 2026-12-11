internal import AppKit

/// Template ink for one delivered check or two read checks, tinted by the message's receipt button.
enum MessageReceiptGlyph {
    static let delivered = image(read: false)
    static let read = image(read: true)

    private static func image(read: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 13, height: 11), flipped: false) { _ in
            NSColor.black.setStroke()
            let strokes = NSBezierPath()
            strokes.lineWidth = 1.15
            strokes.lineCapStyle = .round
            strokes.lineJoinStyle = .round
            for start: CGFloat in read ? [1, 4.8] : [2.9] {
                strokes.move(to: NSPoint(x: start, y: 5.2))
                strokes.line(to: NSPoint(x: start + 2.4, y: 2.8))
                strokes.line(to: NSPoint(x: start + 7.1, y: 8))
            }
            strokes.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }
}
