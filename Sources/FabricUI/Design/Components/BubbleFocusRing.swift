package import AppKit

/// The keyboard focus ring of a bubble (DESIGN.md C5 Selection): the system ring drawn around the bubble's path, tail
/// included, rather than around the view's rectangle. A view that holds a bubble and takes focus returns these from
/// `focusRingMaskBounds` and `drawFocusRingMask()`; the view must be flipped, as the transcript's rows are, since
/// `BubbleShape` builds its paths with y growing down.
///
/// ```swift
/// override var focusRingMaskBounds: NSRect { BubbleFocusRing.maskBounds(body: bodyFrame, style: style) }
/// override func drawFocusRingMask() { BubbleFocusRing.drawMask(body: bodyFrame, style: style) }
/// ```
@MainActor
package enum BubbleFocusRing {
    /// The bubble's outline around `body` in a flipped view's coordinates.
    package static func path(body: CGRect, style: BubbleStyle) -> NSBezierPath {
        NSBezierPath(cgPath: BubbleShape.path(body: body, side: style.side, tail: style.tail, scale: style.scale, direction: style.direction))
    }

    /// The bounds of the ring's mask: the outline's bounding box, tail included.
    package static func maskBounds(body: CGRect, style: BubbleStyle) -> CGRect {
        BubbleShape.path(body: body, side: style.side, tail: style.tail, scale: style.scale, direction: style.direction).boundingBoxOfPath
    }

    /// Fills the outline, which the system turns into the ring around it.
    package static func drawMask(body: CGRect, style: BubbleStyle) {
        NSColor.black.setFill()
        path(body: body, style: style).fill()
    }
}
