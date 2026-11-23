package import AppKit
internal import FabricComponents

/// Right-to-left placement of frames a view computes by hand (DESIGN.md 3.0): in a right-to-left language every
/// horizontal value is measured from the container's right edge instead of its left, corner marks included. A view that
/// frames its parts by hand computes them left to right, as the geometry tables give them, and passes each frame
/// through its mirror, so one layout serves both directions; a frame that spans or is centred in the container comes
/// back where it was.
///
/// ```swift
/// let mirror = LayoutMirror(self)
/// glyph.frame = mirror(CGRect(x: 9, y: 6, width: 13, height: 13))
/// ```
nonisolated package struct LayoutMirror: Equatable {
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

    /// The shared geometry for the app's existing layout API.
    private var horizontal: HorizontalLayoutMirror {
        HorizontalLayoutMirror(minX: minX, maxX: maxX, direction: rightToLeft ? .rightToLeft : .leftToRight)
    }

    /// `rect`, given from the container's left edge, measured from its leading edge: the same rect left to right, its
    /// reflection across the container's middle right to left.
    package func callAsFunction(_ rect: CGRect) -> CGRect {
        horizontal(rect)
    }

    /// The left edge of a span `width` wide whose leading edge is at `x`, measured from the container's leading edge.
    package func x(_ x: CGFloat, width: CGFloat) -> CGFloat {
        horizontal.x(x, width: width)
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

/// The parts a view lays out by hand left to right and then mirrors: remembers the mirror the last pass applied, so the
/// next pass starts from the parts' left-to-right frames. A pass reads frames it set earlier (the name's end, the
/// chevron's), and a part a pass leaves alone keeps the frame an earlier pass gave it; both read the left-to-right
/// geometry, and the pass mirrors every part once at its end.
///
/// ```swift
/// mirrored.begin(parts)
/// // frame the parts left to right
/// mirrored.end(parts, LayoutMirror(self))
/// ```
@MainActor
package struct MirroredParts {
    /// The mirror the last pass applied, nil when it left the parts left to right.
    private var applied: LayoutMirror?

    /// Parts never mirrored.
    package init() {}

    /// Puts the left-to-right frames back on `parts`, the same parts the last pass ended with.
    package mutating func begin(_ parts: [NSView]) {
        applied?.apply(to: parts)
        applied = nil
    }

    /// Mirrors `parts`, now framed left to right, with `mirror`.
    package mutating func end(_ parts: [NSView], _ mirror: LayoutMirror) {
        mirror.apply(to: parts)
        applied = mirror.rightToLeft ? mirror : nil
    }
}
