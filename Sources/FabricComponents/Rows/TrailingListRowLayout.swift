package import AppKit

/// Reserves a row's trailing labels or actions before placing its main text.
nonisolated package struct TrailingListRowLayout {
    /// The row's leading text inset.
    package let leading: CGFloat
    /// The first available point before the placed trailing views.
    private var trailing: CGFloat

    /// Begins with the same inset on both sides of the row.
    package init(in bounds: CGRect, inset: CGFloat) {
        leading = bounds.minX + inset
        trailing = bounds.maxX - inset
    }

    /// The title's remaining measure once the required trailing views have their slots.
    package var available: CGFloat { max(trailing - leading, 0) }

    /// Reserves a native control or label of a measured width, leaving its gap on the leading side.
    package mutating func reserve(width: CGFloat, gap: CGFloat, y: CGFloat, height: CGFloat) -> CGRect {
        let frame = CGRect(x: trailing - width, y: y, width: width, height: height)
        trailing = frame.minX - gap
        return frame
    }
}
