public import AppKit

/// The C63 search field's rounded outline and the idle query viewport between its magnifier and clear button.
@MainActor
public struct SearchFieldViewport {
    /// The search field's bounds in its drawing coordinates.
    private let frame: CGRect
    /// The radius used by its background and focus ring.
    private let radius: CGFloat

    /// Shares the field's measured bounds and corner radius.
    public init(frame: CGRect, radius: CGFloat) {
        self.frame = frame
        self.radius = radius
    }

    /// The shared background, focus silhouette and query clip.
    public var outline: NSBezierPath {
        NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
    }

    /// Allows the token's full height within the field while keeping both control slots clear.
    public func textClip(in textRect: CGRect) -> CGRect {
        frame.intersection(CGRect(x: textRect.minX, y: frame.minY, width: textRect.width, height: frame.height))
    }

    /// Uses the visible width for idle text layout. The editor can still scroll through the original text.
    public func idleContainer(in textRect: CGRect, inset: CGFloat, padding: CGFloat) -> NSTextContainer {
        let width = max(0, textClip(in: textRect).width - 2 * inset)
        let container = NSTextContainer(size: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        container.maximumNumberOfLines = 1
        container.lineBreakMode = .byTruncatingTail
        container.lineFragmentPadding = padding
        return container
    }

    /// The same clip applies to token fills, badges and glyphs.
    public func drawIdleText(in textRect: CGRect, _ draw: () -> Void) {
        let clip = textClip(in: textRect)
        guard !clip.isEmpty else {
            return
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        outline.addClip()
        NSBezierPath(rect: clip).addClip()
        draw()
    }
}
