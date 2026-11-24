package import AppKit

/// Places the reaction picker next to its anchor within the area below the window's toolbar.
nonisolated package enum ReactionPickerPlacement {
    /// Fits the card below the anchor when there is room, with the same edge margin as the message menus.
    package static func frame(of natural: CGSize, from anchor: CGRect, in window: CGRect, toolbarHeight: CGFloat, flipped: Bool) -> CGRect {
        let toolbar = min(max(0, toolbarHeight), window.height)
        var area = window
        area.size.height -= toolbar
        if flipped { area.origin.y += toolbar }
        let size = MenuCardViewport.fittedSize(natural, in: area)
        let gap = MenuCardViewport.margin / 2
        let below = flipped ? area.maxY - anchor.maxY : anchor.minY - area.minY
        let fitsBelow = below >= size.height + gap + MenuCardViewport.margin
        let y = if flipped {
            fitsBelow ? anchor.maxY + gap : anchor.minY - gap - size.height
        } else {
            fitsBelow ? anchor.minY - gap - size.height : anchor.maxY + gap
        }
        let preferred = CGPoint(x: anchor.minX, y: y)
        return CGRect(origin: MenuCardViewport.origin(preferred, size: size, in: area), size: size)
    }
}
