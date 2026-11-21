package import AppKit

/// The member window's read-only columns and the roster's hover or keyboard plate.
package enum MemberRowLayout {
    /// The measured read-only row pitch.
    nonisolated package static let summaryHeight: CGFloat = 32
    /// Fixed membership-caption column at the trailing edge.
    private nonisolated static let captionWidth: CGFloat = 72
    /// The read-only name and membership caption use the same line height.
    private nonisolated static let lineHeight: CGFloat = 18

    /// Gives the membership caption its own column before fitting the member's name.
    nonisolated package static func summary(in bounds: CGRect, inset: CGFloat, gap: CGFloat) -> (name: CGRect, caption: CGRect) {
        let y = bounds.midY - lineHeight / 2
        var slots = TrailingListRowLayout(in: bounds, inset: inset)
        let caption = slots.reserve(width: captionWidth, gap: gap, y: y, height: lineHeight)
        return (CGRect(x: slots.leading, y: y, width: slots.available, height: lineHeight), caption)
    }

    /// The actual plate under a row when its roster menu is visible on hover or keyboard focus.
    package static func drawRosterPlate(in bounds: CGRect, inset: CGFloat, verticalInset: CGFloat, radius: CGFloat, colour: NSColor) {
        let plate = bounds.insetBy(dx: inset, dy: verticalInset)
        colour.setFill()
        NSBezierPath(roundedRect: plate, xRadius: radius, yRadius: radius).fill()
    }
}

/// Positions the existing passive coverage line above the read-only member table.
package final class MemberListPane: NSView {
    /// The height of "Loading all members" when the current read is partial.
    private static let statusHeight: CGFloat = 22
    /// Text setback from the left and right edges.
    private static let statusInset: CGFloat = 12
    /// The coverage text's top offset.
    private static let statusTop: CGFloat = 3
    /// The coverage text line's height.
    private static let statusLine: CGFloat = 16
    /// Keeps table selection and scrolling native.
    private let scroll = NSScrollView()
    /// The existing text drawing view supplied by the app.
    private let status: NSView
    /// Applies the same text style within the kit's measured status strip.
    private let updateStatus: (CGRect) -> Void

    /// Whether the current read is partial.
    package var showsCoverage = false {
        didSet { if showsCoverage != oldValue { needsLayout = true } }
    }

    /// A table and its passive coverage label.
    package init(table: NSTableView, status: NSView, updateStatus: @escaping (CGRect) -> Void) {
        self.status = status
        self.updateStatus = updateStatus
        super.init(frame: .zero)
        scroll.hasVerticalScroller = true
        scroll.documentView = table
        addSubview(status)
        addSubview(scroll)
    }

    /// The native list and label are supplied by the app.
    package required init?(coder: NSCoder) { nil }

    /// Keeps the coverage line in its own strip while resizing the list underneath it.
    package override func layout() {
        super.layout()
        let height = showsCoverage ? Self.statusHeight : 0
        status.frame = CGRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
        scroll.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height - height, 0))
        updateStatus(CGRect(x: Self.statusInset, y: Self.statusTop, width: max(bounds.width - 2 * Self.statusInset, 0), height: Self.statusLine))
    }
}
