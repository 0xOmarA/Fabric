package import AppKit

/// Keeps the View reactions popover inside its window (C-415): below its opener when the list fits there, above
/// when it fits there instead, otherwise on the roomier side cut to the room, and not at all when not even the title and
/// two rows would fit.
nonisolated package enum ReactionsPopoverPlacement {
    /// The side of its opener the list hangs from.
    package enum Side: Equatable, Sendable {
        /// Under the opener, as the list first opens.
        case below
        /// Over the opener, when only that side has the room.
        case above
    }

    /// Where a list that fits goes and how tall it may be.
    package struct Fit: Equatable, Sendable {
        /// The side of the opener.
        package let side: Side
        /// The tallest the popover may be there; its people scroll past it.
        package let height: CGFloat

        /// A fit on `side` at most `height` points tall.
        package init(side: Side, height: CGFloat) {
            self.side = side
            self.height = height
        }
    }

    /// Clearance between the reaction pills and the list.
    package static let gap: CGFloat = 4

    /// Where a list `natural` points tall fits between its `anchor` and the edges of `area` (both in one coordinate
    /// system, `flipped` when y grows downwards), keeping the menus' margin from the window's edge; nil when the anchor
    /// is outside the area or neither side has `minimum` points.
    package static func fit(natural: CGFloat, minimum: CGFloat, anchor: CGRect, in area: CGRect, flipped: Bool) -> Fit? {
        guard anchor.intersects(area) else { return nil }
        let reserve = gap + MenuCardViewport.margin
        let below = (flipped ? area.maxY - anchor.maxY : anchor.minY - area.minY) - reserve
        let above = (flipped ? anchor.minY - area.minY : area.maxY - anchor.maxY) - reserve
        if below >= natural { return Fit(side: .below, height: natural) }
        if above >= natural { return Fit(side: .above, height: natural) }
        let side: Side = below >= above ? .below : .above
        let room = max(below, above)
        return room >= minimum ? Fit(side: side, height: room.rounded(.down)) : nil
    }

    /// Align with the leading pill. Near the edge, slide only as far as needed to stay within the pane.
    package static func frame(
        size: CGSize, minimum: CGFloat, anchor: CGRect, in area: CGRect, flipped: Bool, rightToLeft: Bool
    ) -> CGRect? {
        let margin = MenuCardViewport.margin
        guard area.width >= size.width + 2 * margin,
              let fit = fit(natural: size.height, minimum: minimum, anchor: anchor, in: area, flipped: flipped) else { return nil }
        let leading = rightToLeft ? anchor.maxX - size.width : anchor.minX
        let x = min(max(leading, area.minX + margin), area.maxX - margin - size.width)
        let y = flipped == (fit.side == .below) ? anchor.maxY + gap : anchor.minY - gap - fit.height
        return CGRect(x: x, y: y, width: size.width, height: fit.height)
    }
}
