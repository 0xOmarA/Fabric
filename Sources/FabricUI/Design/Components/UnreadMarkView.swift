package import AppKit

/// The three unread marks (DESIGN.md C3); they differ in shape, so Differentiate Without Color needs nothing more.
nonisolated package enum UnreadMark: Sendable, Hashable, CaseIterable {
    /// A 10 pt filled circle: unread messages.
    case dot
    /// The `at` symbol at 12 pt semibold: a mention of the user.
    case mention
    /// A 10 pt circle stroked 1.5 pt: unread in a muted conversation.
    case mutedUnread
}

/// Whether the mark sits on a selected row, where it turns white [M 08, 41b].
nonisolated package enum MarkEmphasis: Sendable, Hashable, CaseIterable {
    /// On an unselected row: `unread`.
    case normal
    /// On the selected row: white.
    case selected
}

/// Draws an unread mark centred in its bounds (DESIGN.md C3). In a row the view's centre sits `unreadCentreX` (19 pt)
/// from the sidebar's leading edge, level with the row's vertical centre: `UnreadMarkView.frame(centredAt:)`.
///
/// ```swift
/// let mark = UnreadMarkView(mark: .dot)
/// mark.frame = UnreadMarkView.frame(rowHeight: 86, layoutDirection: .leftToRight, rowWidth: 320)
/// ```
package final class UnreadMarkView: NSView {
    /// The mark.
    package var mark: UnreadMark {
        didSet { needsDisplay = true }
    }
    /// Whether it sits on the selected row.
    package var emphasis: MarkEmphasis = .normal {
        didSet { needsDisplay = true }
    }

    /// The side of the square the mark is drawn in: wide enough for the 12 pt `at` symbol.
    package static let side: CGFloat = 14
    /// The muted mark's stroke.
    package static let mutedStroke: CGFloat = 1.5
    /// The mention symbol's size.
    package static let mentionPointSize: CGFloat = 12

    /// A view drawing `mark`.
    package init(mark: UnreadMark) {
        self.mark = mark
        super.init(frame: CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
        setAccessibilityElement(false)
    }

    /// Marks are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The mark's frame in a row of `rowHeight` and `rowWidth`, its centre `unreadCentreX` from the leading edge.
    package static func frame(rowHeight: CGFloat, rowWidth: CGFloat, layoutDirection: LayoutDirection) -> CGRect {
        let inset = FabricMetric[.unreadCentreX]
        let centreX = layoutDirection == .leftToRight ? inset : rowWidth - inset
        return CGRect(x: centreX - side / 2, y: rowHeight / 2 - side / 2, width: side, height: side)
    }

    /// The colour the mark draws in, in `appearance`.
    package func inkColour(in appearance: DesignAppearance) -> SRGBValue {
        FabricColor.resolved(emphasis == .selected ? .white : .unread, in: appearance)
    }

    /// Draws the mark.
    override package func draw(_ dirtyRect: NSRect) {
        let appearance = DesignAppearance(effectiveAppearance)
        let ink = inkColour(in: appearance).color
        let centre = CGPoint(x: bounds.midX, y: bounds.midY)
        let dot = FabricMetric[.unreadDot]
        let circle = CGRect(x: centre.x - dot / 2, y: centre.y - dot / 2, width: dot, height: dot)
        switch mark {
        case .dot:
            ink.setFill()
            NSBezierPath(ovalIn: circle).fill()
        case .mutedUnread:
            ink.setStroke()
            let ring = NSBezierPath(ovalIn: circle.insetBy(dx: Self.mutedStroke / 2, dy: Self.mutedStroke / 2))
            ring.lineWidth = Self.mutedStroke
            ring.stroke()
        case .mention:
            guard let symbol = FabricSymbol.image(.mention, pointSize: Self.mentionPointSize, weight: .semibold) else {
                return
            }
            let size = symbol.size
            let rect = CGRect(x: centre.x - size.width / 2, y: centre.y - size.height / 2, width: size.width, height: size.height)
            let tinted = NSImage(size: size, flipped: false) { bounds in
                symbol.draw(in: bounds)
                ink.set()
                bounds.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: rect)
        }
    }
}
