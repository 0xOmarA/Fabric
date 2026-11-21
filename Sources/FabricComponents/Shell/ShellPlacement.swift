package import AppKit

extension WindowFieldSurface {
    /// Places the rail and split on the same window field, including the optional bottom shelf.
    nonisolated package struct ShellPlacement {
        /// The navigation rail, from the toolbar down to the call strip.
        package let rail: CGRect
        /// The native split holding the list and conversation.
        package let split: CGRect
        /// The across-window account notice, if active.
        package let accountNotice: CGRect?
        /// The call strip at the window floor, if active.
        package let callStrip: CGRect?

        /// The shell resolves its token dimensions and the active accessory heights.
        package init(in bounds: CGRect, toolbar: CGFloat, railWidth: CGFloat, gutter: CGFloat, rightToLeft: Bool,
                     accountNoticeHeight: CGFloat, callStripHeight: CGFloat) {
            let splitWidth = max(bounds.width - railWidth, 0)
            rail = CGRect(
                x: rightToLeft ? bounds.width - railWidth : 0, y: toolbar,
                width: railWidth, height: max(bounds.height - toolbar - callStripHeight, 0))
            let shelf = accountNoticeHeight > 0 ? accountNoticeHeight + gutter : 0
            split = CGRect(
                x: rightToLeft ? 0 : railWidth, y: toolbar, width: splitWidth,
                height: max(bounds.height - toolbar - gutter - callStripHeight - shelf, 0))
            accountNotice = accountNoticeHeight > 0 ? CGRect(
                x: rightToLeft ? gutter : railWidth, y: bounds.height - callStripHeight - gutter - accountNoticeHeight,
                width: max(splitWidth - gutter, 0), height: accountNoticeHeight) : nil
            callStrip = callStripHeight > 0 ?
                CGRect(x: 0, y: bounds.height - callStripHeight, width: bounds.width, height: callStripHeight) : nil
        }
    }
}
