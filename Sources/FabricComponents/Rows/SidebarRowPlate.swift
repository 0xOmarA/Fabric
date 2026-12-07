package import AppKit

/// The fill, focus outline and DM separator shared by sidebar conversations and section headers (C33, C34, SM64).
nonisolated package struct SidebarRowPlate: Sendable {
    /// The measured placements of the plate inside the table row.
    package enum Variant: Sendable {
        /// Home conversation with an inset pill and an inset focus path.
        case compactConversation
        /// DM preview with an edge-to-edge fill, an inset focus path and a bottom separator.
        case directMessage
        /// Section header with its focus path centred on the pill edge, below any preceding gap.
        case section(gap: CGFloat)
    }

    /// The sidebar's theme-independent geometry, supplied from the design tokens.
    package struct Metrics: Sendable {
        /// The inset of the compact fill from both edges of the pane.
        fileprivate let compactInset: CGFloat
        /// The corner radius of the compact fill.
        fileprivate let compactRadius: CGFloat
        /// The corner radius of a section header's fill, Slack's 4 pt, smaller than a conversation's.
        fileprivate let sectionRadius: CGFloat
        /// The clear space between the conversation's focus stroke and the fill edge.
        fileprivate let focusMargin: CGFloat
        /// The stroke width of either keyboard focus treatment.
        fileprivate let focusWidth: CGFloat

        /// Uses the common sidebar inset, radii and focus tokens in every placement.
        package init(compactInset: CGFloat, compactRadius: CGFloat, sectionRadius: CGFloat, focusMargin: CGFloat, focusWidth: CGFloat) {
            self.compactInset = compactInset
            self.compactRadius = compactRadius
            self.sectionRadius = sectionRadius
            self.focusMargin = focusMargin
            self.focusWidth = focusWidth
        }
    }

    /// The exact bounds shared by hover, selection and tests that inspect the plate.
    package let fillRect: CGRect
    /// The centreline of the keyboard focus stroke when the row has the cursor.
    package let focusRect: CGRect
    /// The DM hairline lies inside the fill's last point.
    package let separatorRect: CGRect?
    /// The plate's corner radius, zero for the full-width DM placement.
    package let radius: CGFloat
    /// The corner radius of the focus centreline.
    private let focusRadius: CGFloat
    /// The thickness of the focus stroke.
    private let focusWidth: CGFloat
    /// The divider between previews is one point, measured in the DM list.
    private static let separatorHeight: CGFloat = 1

    /// Resolves the fill, outline and separator once in AppKit table coordinates.
    package init(_ variant: Variant, in bounds: CGRect, metrics: Metrics) {
        let inset: CGFloat
        let gap: CGFloat
        let focusInset: CGFloat
        focusWidth = metrics.focusWidth
        switch variant {
        case .compactConversation, .directMessage:
            let isDM: Bool = if case .directMessage = variant { true } else { false }
            inset = isDM ? 0 : metrics.compactInset
            gap = 0
            radius = isDM ? 0 : metrics.compactRadius
            focusInset = metrics.focusMargin + metrics.focusWidth / 2
            focusRadius = metrics.compactRadius - metrics.focusWidth / 2
            separatorRect = isDM
                ? CGRect(x: bounds.minX, y: bounds.maxY - Self.separatorHeight, width: bounds.width, height: Self.separatorHeight)
                : nil
        case .section(let sectionGap):
            inset = metrics.compactInset
            gap = sectionGap
            radius = metrics.sectionRadius
            // The keyboard's ring on a heading is the rows' ring, as Slack draws it.
            focusInset = metrics.focusMargin + metrics.focusWidth / 2
            focusRadius = metrics.compactRadius - metrics.focusWidth / 2
            separatorRect = nil
        }
        fillRect = CGRect(x: bounds.minX + inset, y: bounds.minY + gap, width: max(bounds.width - 2 * inset, 0), height: max(bounds.height - gap, 0))
        focusRect = fillRect.insetBy(dx: focusInset, dy: focusInset)
    }

    /// Paints either hover or native table selection with the same path.
    @MainActor package func drawFill(_ colour: NSColor) {
        colour.setFill()
        NSBezierPath(roundedRect: fillRect, xRadius: radius, yRadius: radius).fill()
    }

    /// Paints the keyboard cursor in the row's resolved theme colour.
    @MainActor package func drawFocus(_ colour: NSColor) {
        colour.setStroke()
        let ring = NSBezierPath(roundedRect: focusRect, xRadius: focusRadius, yRadius: focusRadius)
        ring.lineWidth = focusWidth
        ring.stroke()
    }

    /// Paints the preview separator above the fill when the placement has one.
    @MainActor package func drawSeparator(_ colour: NSColor) {
        guard let separatorRect else {
            return
        }
        colour.setFill()
        separatorRect.fill()
    }
}
