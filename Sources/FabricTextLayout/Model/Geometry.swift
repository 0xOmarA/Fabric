package import CoreGraphics

/// A point in a laid-out text's coordinate space: points from the left edge and down from the top of the text.
///
/// The space is flipped (y grows downwards) because the timeline's views are, so a view adds its row origin and
/// uses the value as is. `Hashable` so measurements that carry geometry can be compared and cached.
package struct LayoutPoint: Sendable, Hashable {
    /// Points from the left edge.
    package let x: Double
    /// Points down from the top.
    package let y: Double

    /// A point at `x`, `y`.
    package init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// A size in points.
package struct LayoutSize: Sendable, Hashable {
    /// Width in points.
    package let width: Double
    /// Height in points.
    package let height: Double

    /// A size of `width` by `height`.
    package init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

/// A rectangle in a laid-out text's flipped coordinate space (`LayoutPoint`).
///
/// Interactive regions, decorations and selection highlights are lists of these. `CGRect` is not `Hashable`, so
/// the layout results use this type and convert at the drawing edge.
package struct LayoutRect: Sendable, Hashable {
    /// Left edge.
    package let x: Double
    /// Top edge.
    package let y: Double
    /// Width.
    package let width: Double
    /// Height.
    package let height: Double

    /// A rectangle with its top-left corner at `x`, `y`.
    package init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// The right edge.
    package var maxX: Double { x + width }

    /// The bottom edge.
    package var maxY: Double { y + height }

    /// Whether `point` lies inside, edges at the top and left included, so adjacent rectangles never both claim
    /// a point.
    package func contains(_ point: LayoutPoint) -> Bool {
        point.x >= x && point.x < maxX && point.y >= y && point.y < maxY
    }

    /// The rectangle as Core Graphics draws it.
    package var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

/// The typographic metrics of one line, from `CTLineGetTypographicBounds`.
package struct LineMetrics: Sendable, Hashable {
    /// Distance from the baseline to the top of the line.
    package let ascent: Double
    /// Distance from the baseline to the bottom of the line.
    package let descent: Double
    /// Extra space Core Text adds below the line.
    package let leading: Double
    /// Typographic width, trailing whitespace included.
    package let width: Double

    /// The height the line occupies in the text: ascent, descent and leading.
    package var height: Double { ascent + descent + leading }
}

/// Where one glyph of a run sits, read by `CoreTextBridge.glyphExtents(of:)`.
struct GlyphExtent: Hashable {
    /// The UTF-16 offset of the first character the glyph shows.
    let stringIndex: Int
    /// Horizontal position relative to the line origin.
    let x: Double
    /// Horizontal advance.
    let advance: Double
}
