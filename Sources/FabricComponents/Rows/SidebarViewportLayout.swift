package import AppKit

/// Measures the conversation pane around its permanent chrome, recovery rows and health footer.
nonisolated package struct SidebarViewportLayout {
    /// Space inside the scroll document after its final conversation.
    package static let endInset: CGFloat = 10
    /// The title and its optional bottom rule.
    package let header: CGRect
    /// The separator under Home and a space, with no pitch in DMs.
    package let headerRule: CGRect
    /// The notice for a failed scoped read, above the still usable rows.
    package let notice: CGRect
    /// The scrollable recovery rows above the current conversations.
    package let held: CGRect
    /// The edge drawn only while the health footer is present.
    package let footerRule: CGRect
    /// The initial span before any orphaned section heading is trimmed from the viewport.
    package let availableListHeight: CGFloat
    /// Whether the footer's boundary has something to separate.
    package let showsFooterRule: Bool

    /// Reserves space for the visible state without placing rows behind the footer or status bars. `footerHeight` is the
    /// part of `bounds` the footer covers from its bottom edge; `footerShown` says whether a footer shows at all, also one
    /// placed below `bounds` (it covers nothing then, yet the list still ends at its rule), and is `footerHeight > 0`
    /// when not given.
    package init(
        in bounds: CGRect, headerHeight: CGFloat, ruleHeight: CGFloat, heldHeight: CGFloat, footerHeight: CGFloat, liveListHeight: CGFloat,
        noticeHeight: CGFloat = 0, footerShown: Bool? = nil
    ) {
        let shown = footerShown ?? (footerHeight > 0)
        let titleY = bounds.maxY - headerHeight
        let ruleY = titleY - ruleHeight
        let stripTop = ruleY - noticeHeight
        let reserve = shown ? SidebarFooterEdge.reserve : 0
        let available = stripTop - bounds.minY - footerHeight - reserve
        let visibleHeld = SidebarHeldRows.visibleHeight(requested: heldHeight, available: available, liveList: liveListHeight)
        header = CGRect(x: bounds.minX, y: titleY, width: bounds.width, height: headerHeight)
        headerRule = CGRect(x: bounds.minX, y: ruleY, width: bounds.width, height: ruleHeight)
        notice = CGRect(x: bounds.minX, y: stripTop, width: bounds.width, height: noticeHeight)
        held = CGRect(x: bounds.minX, y: stripTop - visibleHeld, width: bounds.width, height: visibleHeld)
        availableListHeight = max(available - visibleHeld, 0)
        footerRule = CGRect(x: bounds.minX, y: bounds.minY + footerHeight + SidebarFooterEdge.breathingSpace,
                            width: bounds.width, height: SidebarFooterEdge.ruleHeight)
        showsFooterRule = shown && availableListHeight > 0
    }

    /// Leaves the heading and its first conversation together when the viewport is initially at the top.
    package func listFrame(endingIn section: ClosedRange<CGFloat>?) -> CGRect {
        let height = SidebarFooterEdge.initialHeight(availableListHeight, section: section)
        return CGRect(x: held.minX, y: held.minY - height, width: held.width, height: height)
    }
}
