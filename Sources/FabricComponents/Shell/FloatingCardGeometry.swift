package import AppKit

/// A card's four corner radii, by reading direction.
nonisolated package struct CornerRadii: Sendable, Hashable {
    /// The top leading corner.
    package let topLeading: CGFloat
    /// The top trailing corner.
    package let topTrailing: CGFloat
    /// The bottom leading corner.
    package let bottomLeading: CGFloat
    /// The bottom trailing corner.
    package let bottomTrailing: CGFloat

    /// Four radii.
    package init(topLeading: CGFloat, topTrailing: CGFloat, bottomLeading: CGFloat, bottomTrailing: CGFloat) {
        self.topLeading = topLeading
        self.topTrailing = topTrailing
        self.bottomLeading = bottomLeading
        self.bottomTrailing = bottomTrailing
    }

    /// The same radius at every corner.
    package init(uniform radius: CGFloat) {
        self.init(topLeading: radius, topTrailing: radius, bottomLeading: radius, bottomTrailing: radius)
    }

    /// The radii less `amount`, none below 0: the outline of an edge inset by `amount` stays concentric.
    package func shrunk(by amount: CGFloat) -> CornerRadii {
        CornerRadii(
            topLeading: max(0, topLeading - amount), topTrailing: max(0, topTrailing - amount), bottomLeading: max(0, bottomLeading - amount),
            bottomTrailing: max(0, bottomTrailing - amount))
    }

    /// Whether every corner has the same radius, which a layer's `cornerRadius` can draw alone.
    package var isUniform: Bool {
        topLeading == topTrailing && topLeading == bottomLeading && topLeading == bottomTrailing
    }
}

/// The card's top view, holding its rim, edge, highlight and seam above whatever the card's content draws. It takes no
/// clicks and is not an accessibility element.
package final class CardEdgeOverlay: NSView {
    /// Clicks pass through to the content.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// Not an element.
    override package func isAccessibilityElement() -> Bool {
        false
    }
}
