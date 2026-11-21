package import AppKit

/// Right-to-left placement of frames a view computes by hand (DESIGN.md 3.0): in a right-to-left language every
/// horizontal value is measured from the container's right edge instead of its left, corner marks included. A view that
/// frames its parts by hand computes them left to right, as the geometry tables give them, and passes each frame
/// through its mirror, so one layout serves both directions; a frame that spans or is centred in the container comes
/// back where it was.
///
/// ```swift
/// let mirror = HorizontalLayoutMirror(self)
/// glyph.frame = mirror(CGRect(x: 9, y: 6, width: 13, height: 13))
/// ```
nonisolated package struct HorizontalLayoutMirror: Equatable {
    /// The container's left edge.
    package let minX: CGFloat
    /// The container's right edge.
    package let maxX: CGFloat
    /// Whether the container is laid out right to left.
    package let rightToLeft: Bool

    /// The mirror of the span from `minX` to `maxX` laid out in `direction`.
    package init(minX: CGFloat = 0, maxX: CGFloat, direction: NSUserInterfaceLayoutDirection) {
        self.minX = minX
        self.maxX = maxX
        self.rightToLeft = direction == .rightToLeft
    }

    /// The mirror of a container `width` wide from x 0 laid out in `direction`.
    package init(width: CGFloat, direction: NSUserInterfaceLayoutDirection) {
        self.init(maxX: width, direction: direction)
    }

    /// The mirror of `view`'s bounds in the view's own layout direction.
    @MainActor
    package init(_ view: NSView) {
        self.init(minX: view.bounds.minX, maxX: view.bounds.maxX, direction: view.userInterfaceLayoutDirection)
    }

    /// `rect`, given from the container's left edge, measured from its leading edge: the same rect left to right, its
    /// reflection across the container's middle right to left.
    package func callAsFunction(_ rect: CGRect) -> CGRect {
        guard rightToLeft else {
            return rect
        }
        return CGRect(x: minX + maxX - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
    }

    /// The left edge of a span `width` wide whose leading edge is at `x`, measured from the container's leading edge.
    package func x(_ x: CGFloat, width: CGFloat) -> CGFloat {
        rightToLeft ? minX + maxX - x - width : x
    }

    /// Mirrors the frame of each of `views`, which must all be subviews of the container.
    @MainActor
    package func apply(to views: [NSView]) {
        guard rightToLeft else {
            return
        }
        for view in views {
            view.frame = self(view.frame)
        }
    }
}
