package import AppKit

/// A horizontally scrolling row keeps every pack tab available at the C57 pitch.
package final class ComposerPackTabs: NSScrollView {
    /// The visible height and each tab's pitch.
    nonisolated package static let pitch: CGFloat = 32
    /// The picker has equal insets on both sides of the tab viewport.
    nonisolated package static let inset: CGFloat = 12
    /// The active tab's underline.
    private static let underlineHeight: CGFloat = 2
    /// The underline is inset from both ends of the tab.
    private static let underlineInset: CGFloat = 4

    /// The tabs and active mark scroll as one unit.
    package let strip = TabDocument()
    /// The latest selected control scrolled into view when it changed.
    private weak var lastActiveTab: NSView?

    /// Installs an overlay scroller around the measured tab strip.
    package init() {
        super.init(frame: .zero)
        borderType = .noBorder
        drawsBackground = false
        hasHorizontalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        documentView = strip
    }

    /// Pack strips are built in code.
    package required init?(coder: NSCoder) { nil }

    /// Positions all tabs and reveals a newly selected tab without resetting manual scroll.
    package func place(in width: CGFloat, tabs: [NSView], active: NSView?, underline: NSView) {
        let pitch = Self.pitch
        let shownWidth = max(width - 2 * Self.inset, 0)
        frame = CGRect(x: Self.inset, y: 0, width: shownWidth, height: pitch)
        strip.frame = CGRect(x: 0, y: 0, width: max(CGFloat(tabs.count) * pitch, shownWidth), height: pitch)
        for (index, tab) in tabs.enumerated() {
            tab.frame = CGRect(x: CGFloat(index) * pitch, y: 0, width: pitch, height: pitch - Self.underlineHeight)
        }
        underline.isHidden = active == nil
        if let active {
            underline.frame = CGRect(
                x: active.frame.minX + Self.underlineInset, y: pitch - Self.underlineHeight,
                width: pitch - 2 * Self.underlineInset, height: Self.underlineHeight)
            if active !== lastActiveTab {
                strip.scrollToVisible(active.frame)
            }
        }
        lastActiveTab = active
    }

    /// Tabs use the same coordinate system as the rest of the picker.
    package final class TabDocument: NSView {
        /// Coordinates start at the top edge.
        override package var isFlipped: Bool { true }
    }
}
