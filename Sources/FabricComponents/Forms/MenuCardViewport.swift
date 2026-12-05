package import AppKit

/// The C65 viewport used by the main card and each submenu, including their shared placement margins.
nonisolated package struct MenuCardViewport {
    /// The distance from a window edge to a menu.
    package static let margin: CGFloat = 8

    /// The card's visible bounds.
    package let bounds: CGRect
    /// The height of the full list including its padding.
    private let listHeight: CGFloat
    /// Where the pinned action's separator begins in the unscrolled list.
    private let pinnedStart: CGFloat?
    /// Where the rows pinned at the top (a submenu's Back row and its separator, shown in place) end in the unscrolled
    /// list; the rows above it never scroll.
    private let pinnedHeadEnd: CGFloat?
    /// The furthest scroll: the first row top at or past the overflow, so the list's top edge falls between two rows at
    /// the end too; the overflow itself when no row tops were given.
    private let end: CGFloat
    /// The top of the last row that scrolls (not the pinned action), while the list overflows: revealing it scrolls to
    /// `end`, so no fade says more rows lie below it.
    private let lastScrollingTop: CGFloat?

    /// A viewport for the measured rows. A final action can pin together with its separator when the list overflows, and
    /// so can the rows above `pinnedHead` at the top (the lead's decision of 2026-11-24: a submenu shown in place keeps
    /// its Back row). `rowTops` are the unscrolled tops of the list's rows, which the furthest scroll lands on.
    package init(bounds: CGRect, listHeight: CGFloat, pinnedStart: CGFloat?, pinnedHead: CGFloat? = nil, rowTops: [CGFloat] = []) {
        self.bounds = bounds
        self.listHeight = listHeight
        /// Whether the list reaches past the card.
        let overflows = listHeight > bounds.height
        /// The pinned start while the list overflows.
        let pinned = overflows ? pinnedStart : nil
        self.pinnedStart = pinned
        /// The pinned head's end while the list overflows.
        let head = overflows ? pinnedHead : nil
        self.pinnedHeadEnd = head
        /// How far the list reaches past the card.
        let overflow = max(0, listHeight - bounds.height)
        /// The height the head keeps.
        let headHeight = head ?? 0
        /// The furthest scroll found.
        var end = overflow
        if overflow > 0 {
            /// The row top read next.
            var index = 0
            /// The least scrolling row top at or past the overflow, below the head, so far.
            var found = CGFloat.greatestFiniteMagnitude
            while index < rowTops.count {
                /// The row top at `index`.
                let top = rowTops[index]
                if top >= overflow + headHeight - 0.5, top >= headHeight - 0.5, top < found, top < (pinned ?? listHeight) {
                    found = top
                }
                index += 1
            }
            if found < CGFloat.greatestFiniteMagnitude {
                end = found - headHeight
            }
        }
        self.end = end
        lastScrollingTop = overflows ? rowTops.filter { $0 < (pinned ?? listHeight) }.max() : nil
    }

    /// The portion of the host below the toolbar, in the host's own coordinates.
    package static func placementBounds(in host: CGRect, contentLayout: CGRect, toolbar: CGRect?, flipped: Bool) -> CGRect {
        let layout = host.intersection(contentLayout)
        let visible = layout.isEmpty ? host : layout
        guard let toolbar, !toolbar.isEmpty else { return visible }
        let lower = flipped ? min(visible.maxY, max(visible.minY, toolbar.maxY)) : visible.minY
        let upper = flipped ? visible.maxY : max(visible.minY, min(visible.maxY, toolbar.minY))
        return CGRect(x: visible.minX, y: lower, width: visible.width, height: upper - lower)
    }

    /// Caps the measured size and keeps both edges of the result inside the host, even when a submenu opens to the left.
    package static func fittedSize(_ natural: CGSize, in host: CGRect) -> CGSize {
        CGSize(width: min(natural.width, max(0, host.width - 2 * margin)),
               height: min(natural.height, max(0, host.height - 2 * margin)))
    }

    /// The y of a card `height` tall in `host`: opening down from `top` (the card's top edge there) when it fits below,
    /// else up to `bottom` (its bottom edge there) when it fits above, else on the side with more room; kept inside the
    /// host, so a card taller than the room takes the whole height below the title bar and scrolls. `top` and `bottom`
    /// are y values in the host, which `flipped` says grows downward (the owner's report of 2026-11-23: the More menu
    /// opened at the same place for the first and the last message).
    package static func openingY(downFrom top: CGFloat, upTo bottom: CGFloat, height: CGFloat, in host: CGRect, flipped: Bool) -> CGFloat {
        // Distances below the host's top edge.
        let depth = { (y: CGFloat) in flipped ? y - host.minY : host.maxY - y }
        let below = depth(top)
        let above = depth(bottom) - height
        let floor = host.height - margin
        let cardTop: CGFloat
        if below >= margin, below + height <= floor {
            cardTop = below
        } else if above >= margin, above + height <= floor {
            cardTop = above
        } else {
            cardTop = floor - below >= depth(bottom) - margin ? below : above
        }
        let kept = min(max(cardTop, margin), max(margin, floor - height))
        return flipped ? host.minY + kept : host.maxY - kept - height
    }

    /// The y of a card `height` tall in `host` that opens up first: its bottom edge at `bottom` when it fits above, else
    /// as `openingY(downFrom:upTo:height:in:flipped:)` places it, down from `top` when it fits below.
    package static func openingY(upTo bottom: CGFloat, downFrom top: CGFloat, height: CGFloat, in host: CGRect, flipped: Bool) -> CGFloat {
        let above = (flipped ? bottom - host.minY : host.maxY - bottom) - height
        if above >= margin, above + height <= host.height - margin {
            return flipped ? host.minY + above : host.maxY - above - height
        }
        return openingY(downFrom: top, upTo: bottom, height: height, in: host, flipped: flipped)
    }

    /// The height a card whose rows do not all fit in `limit` takes: the list's visible part ends between two rows
    /// where that keeps at least half of it, so no row shows only in part at the scrolling edge. `rowBottoms` are the
    /// list rows' bottoms in the unscrolled card, `pinnedHeight` the room a pinned last action keeps at the foot.
    package static func snappedHeight(_ limit: CGFloat, natural: CGFloat, rowBottoms: [CGFloat], pinnedHeight: CGFloat) -> CGFloat {
        guard natural > limit else {
            return natural
        }
        /// The height the scrolling rows may take.
        let room = limit - pinnedHeight
        // A plain index loop: a closure, or a `for … where` over a mutated variable, crashed Swift 6.4's emit-module.
        /// The lowest row bottom within `room` so far.
        var edge: CGFloat = 0
        /// The row bottom read next.
        var index = 0
        while index < rowBottoms.count {
            /// The row bottom at `index`.
            let candidate = rowBottoms[index]
            if candidate <= room, candidate > edge {
                edge = candidate
            }
            index += 1
        }
        guard edge >= room / 2 else {
            return limit
        }
        return edge + pinnedHeight
    }

    /// The card's preferred origin after applying the same margin to each edge.
    package static func origin(_ preferred: CGPoint, size: CGSize, in host: CGRect) -> CGPoint {
        CGPoint(x: min(max(preferred.x, host.minX + margin), host.maxX - margin - size.width),
                y: min(max(preferred.y, host.minY + margin), host.maxY - margin - size.height))
    }

    /// Keeps a highlighted row at its previous window position when growth allows, then fits the whole card.
    package static func updatedOrigin(
        _ preferred: CGPoint, size: CGSize, in host: CGRect, rowShiftFromTop: CGFloat, flipped: Bool
    ) -> CGPoint {
        let y = flipped ? preferred.y - rowShiftFromTop : preferred.y + rowShiftFromTop
        return origin(CGPoint(x: preferred.x, y: y), size: size, in: host)
    }

    /// The drawable area for the rows that scroll, below the pinned head and above the pinned action when present.
    package var listClip: CGRect {
        let head = pinnedHeadEnd ?? 0
        return CGRect(x: bounds.minX, y: bounds.minY + head, width: bounds.width, height: max(0, bounds.height - pinnedHeight - head))
    }

    /// The list's full overflow, also the distance the pinned action moves up.
    private var overflow: CGFloat { max(0, listHeight - bounds.height) }

    /// The space under the scrolling area reserved for the action, divider and ending padding.
    private var pinnedHeight: CGFloat { pinnedStart.map { listHeight - $0 } ?? 0 }

    /// Whether a row belongs to a pinned area, at the foot or at the head.
    package func isPinned(_ row: CGRect) -> Bool { isPinnedFoot(row) || isPinnedHead(row) }

    /// Whether a row belongs to the pinned action at the foot.
    private func isPinnedFoot(_ row: CGRect) -> Bool { pinnedStart.map { row.minY >= $0 } ?? false }

    /// Whether a row belongs to the pinned head.
    private func isPinnedHead(_ row: CGRect) -> Bool { pinnedHeadEnd.map { row.maxY <= $0 + 0.5 } ?? false }

    /// Whether the list scrolls.
    package var scrolls: Bool { overflow > 0 }

    /// Whether rows lie above the visible part of the list at `offset`.
    package func hasMoreAbove(at offset: CGFloat) -> Bool { scrolls && offset > 0.5 }

    /// Whether rows lie below the visible part of the list at `offset`.
    package func hasMoreBelow(at offset: CGFloat) -> Bool { scrolls && offset < end - 0.5 }

    /// The scroller's knob at `offset`, `width` wide and `inset` in from the trailing edge: as long as the visible share of
    /// the list, placed at the offset's share of its travel; nil while the list does not scroll.
    package func scrollerKnob(at offset: CGFloat, width: CGFloat, inset: CGFloat) -> CGRect? {
        guard scrolls else {
            return nil
        }
        let clip = listClip
        let scrolled = clip.height + end
        let length = max(24, (clip.height * clip.height / scrolled).rounded())
        let travel = max(clip.height - length - 2 * inset, 0)
        let y = clip.minY + inset + travel * min(max(offset / end, 0), 1)
        return CGRect(x: clip.maxX - inset - width, y: y, width: width, height: length)
    }

    /// Clamps the scroll offset to the span of the list.
    package func offset(_ proposed: CGFloat) -> CGFloat { min(max(0, proposed), end) }

    /// The least scroll that reveals the entire row selected by keyboard.
    package func offset(revealing row: CGRect, from current: CGFloat) -> CGFloat {
        guard !isPinned(row) else { return offset(current) }
        // The last row is revealed at the list's end, past its bottom padding, so the fade below goes (N28F-3).
        if let lastScrollingTop, abs(row.minY - lastScrollingTop) <= 0.5 { return end }
        let clip = listClip
        if row.minY - clip.minY < current { return offset(row.minY - clip.minY) }
        return offset(max(current, row.maxY - clip.maxY))
    }

    /// The row's measured rectangle, preserving its vertical alignment even when only part is visible.
    package func drawn(_ row: CGRect, offset: CGFloat) -> CGRect {
        let shift = isPinnedHead(row) ? 0 : isPinnedFoot(row) ? overflow : offset
        return CGRect(x: bounds.minX, y: row.minY - shift, width: bounds.width, height: row.height)
    }

    /// The intersection outside which a row can neither be clicked nor reported as an accessibility target.
    package func visible(_ row: CGRect, offset: CGFloat) -> CGRect {
        drawn(row, offset: offset).intersection(isPinned(row) ? bounds : listClip)
    }
}
