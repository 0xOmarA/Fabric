package import AppKit

/// C66's fixed title and scrolling reaction groups.
package final class ReactionsPopoverView: NSView {
    /// One already bound row in the scrolling body.
    package struct Row {
        /// A native compact group heading, result or notice.
        package let view: NSView
        /// Marks a new group and its gap from the preceding group.
        package let startsGroup: Bool

        /// The narrow presentation input supplied by the reaction list.
        package init(view: NSView, startsGroup: Bool = false) {
            self.view = view
            self.startsGroup = startsGroup
        }
    }

    /// The popover's reading width.
    package static let width: CGFloat = 300
    /// The viewport grows to this height, after which the people scroll.
    package static let maximumHeight: CGFloat = 420
    /// The title strip above the scrolling content.
    package static let titleHeight: CGFloat = 36
    /// The bottom margin and clear gap between neighbouring groups.
    private static let groupGap: CGFloat = 8
    /// The title's leading and trailing inset.
    private static let titleInset: CGFloat = 14
    /// The title's type size.
    package static let titlePointSize: CGFloat = 13.5
    /// The native scroll region is visible beneath the fixed title.
    private let scroll = NSScrollView()
    /// The document uses the same top-down coordinates as its compact rows.
    private let document = ReactionsPopoverDocument()
    /// The title outside the scroll region.
    private let title: NSTextField
    /// The compact geometry of the real portrait and name slots.
    private let variant: CompactListRowVariant

    /// Makes a native list at the reaction popover's compact width.
    package init(title words: String, font: NSFont, ink: NSColor, variant: CompactListRowVariant) {
        self.variant = variant
        title = NSTextField(labelWithString: words)
        super.init(frame: CGRect(x: 0, y: 0, width: Self.width, height: Self.titleHeight + variant.height))
        title.font = font
        title.textColor = ink
        title.setAccessibilityRole(.staticText)
        title.cell?.setAccessibilityRole(.staticText)
        addSubview(title)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        addSubview(scroll)
        setAccessibilityLabel(words)
    }

    /// The popover is composed in code.
    package required init?(coder: NSCoder) { nil }

    /// Fixed title and body flow from the top.
    package override var isFlipped: Bool { true }

    /// Replaces the compact rows and returns the size for the native presenter.
    package func show(_ rows: [Row]) -> CGSize {
        document.subviews.forEach { $0.removeFromSuperview() }
        var y: CGFloat = 0
        for (index, row) in rows.enumerated() {
            if row.startsGroup && index > 0 { y += Self.groupGap }
            y = append(row.view, at: y)
        }
        document.setFrameSize(CGSize(width: Self.width, height: y + Self.groupGap))
        let fitted = CGSize(width: Self.width, height: min(Self.titleHeight + document.frame.height, Self.maximumHeight))
        setFrameSize(fitted)
        place()
        return fitted
    }

    /// Places one measured compact row into the document.
    private func append(_ view: NSView, at y: CGFloat) -> CGFloat {
        view.frame = CGRect(x: 0, y: y, width: Self.width, height: variant.height)
        document.addSubview(view)
        return view.frame.maxY
    }

    /// The title and body follow any native popover resize.
    package override func layout() {
        super.layout()
        place()
    }

    /// The fixed title and scrolling viewport use the same top-down height reservation.
    private func place() {
        let height = min(title.fittingSize.height.rounded(.up), Self.titleHeight)
        title.frame = CGRect(
            x: Self.titleInset, y: ((Self.titleHeight - height) / 2).rounded(.down),
            width: max(bounds.width - 2 * Self.titleInset, 0), height: height)
        scroll.frame = CGRect(x: 0, y: Self.titleHeight, width: bounds.width, height: max(bounds.height - Self.titleHeight, 0))
    }
}

/// The mounted compact rows of a reaction popover, measured from the top.
private final class ReactionsPopoverDocument: NSView {
    /// The rows' y positions increase towards the bottom.
    override var isFlipped: Bool { true }
}
