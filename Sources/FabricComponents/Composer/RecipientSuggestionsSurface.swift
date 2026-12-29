public import AppKit

/// The recipient panel meets its field and leaves each complete row reachable.
open class RecipientSuggestionsSurface: ComposerSurfacePlate {
    /// The panel reaches out from both edges of the recipient field.
    package static let overhang: CGFloat = 12
    /// The panel spans the form column's gap to meet the field.
    package static let attachGap: CGFloat = 8
    /// The clearance before and after the first and last rows.
    private static let verticalInset: CGFloat = 12
    /// The shadow and card share these corners.
    private static let radius: CGFloat = 4
    /// The field's text inset combines with the panel's overhang.
    package static let rowInset = overhang + TextFieldChromeVariant.inset
    /// Text wraps inside the panel's measured row columns.
    package static let noticeWidth: CGFloat = 360 - 2 * rowInset
    private var heightLimit: NSLayoutConstraint?
    /// The progress arc's measured square.
    package static let progressSide: CGFloat = 16
    /// Directory search occupies one compact progress row.
    private static let progressHeight: CGFloat = 28
    /// A failed directory lookup adds room above and below its explanation.
    private static let failureInset: CGFloat = 6

    /// Holds native recipient, loading and error rows in their current reading order.
    package let column = AppKitFormLayout.column([], spacing: 0)
    /// Resolves the active appearance's soft shadow. High-contrast appearances can omit it.
    private let shadowStyle: (NSAppearance) -> (colour: NSColor, blur: CGFloat, offset: CGFloat)?

    /// Builds the popover face and measures its overlapping attachment to the field.
    package init(
        scrolls: Bool = false,
        palette: @escaping () -> (fill: NSColor?, edge: NSColor?),
        shadowStyle: @escaping (NSAppearance) -> (colour: NSColor, blur: CGFloat, offset: CGFloat)?
    ) {
        self.shadowStyle = shadowStyle
        super.init(radius: Self.radius, colours: palette)
        translatesAutoresizingMaskIntoConstraints = false
        shadow = NSShadow()
        layer?.masksToBounds = false
        let contents: NSView
        if scrolls {
            let scroll = NSScrollView()
            scroll.translatesAutoresizingMaskIntoConstraints = false
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            let page = FlippedContainerView()
            page.translatesAutoresizingMaskIntoConstraints = false
            scroll.documentView = page
            page.addSubview(column)
            let fit = scroll.heightAnchor.constraint(equalTo: page.heightAnchor)
            fit.priority = .defaultHigh
            let limit = scroll.heightAnchor.constraint(lessThanOrEqualToConstant: 512)
            heightLimit = limit
            NSLayoutConstraint.activate([
                page.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
                page.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
                page.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
                column.leadingAnchor.constraint(equalTo: page.leadingAnchor),
                column.trailingAnchor.constraint(equalTo: page.trailingAnchor),
                column.topAnchor.constraint(equalTo: page.topAnchor),
                column.bottomAnchor.constraint(equalTo: page.bottomAnchor),
                fit, limit,
            ])
            contents = scroll
        } else {
            contents = column
        }
        addSubview(contents)
        NSLayoutConstraint.activate([
            contents.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -Self.overhang),
            contents.trailingAnchor.constraint(equalTo: trailingAnchor, constant: Self.overhang),
            contents.topAnchor.constraint(equalTo: topAnchor, constant: Self.verticalInset - Self.attachGap),
            contents.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.verticalInset),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
    }

    /// Height of the shortest usable panel, including the space around the result.
    package static func minimumHeight(rowHeight: CGFloat) -> CGFloat {
        rowHeight + 2 * verticalInset
    }

    /// Keep the first line of the message exposed. Tell the host if the height has changed.
    package func fit(in available: CGFloat, rowHeight: CGFloat) -> Bool {
        let rows = max(1, floor((available - 2 * Self.verticalInset) / rowHeight))
        guard let heightLimit, heightLimit.constant != rows * rowHeight else { return false }
        heightLimit.constant = rows * rowHeight
        return true
    }

    /// The alignment rectangle excludes the parts of the frame that overlap the field's column.
    override public var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsets(top: Self.attachGap, left: Self.overhang, bottom: 0, right: Self.overhang)
    }

    /// Keeps the one active progress or failure row aligned with the results above it.
    package func appendStatus(_ views: [NSView], loading: Bool) {
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = Self.attachGap
        row.translatesAutoresizingMaskIntoConstraints = false
        let padding = loading ? 0 : Self.failureInset
        row.edgeInsets = NSEdgeInsets(top: padding, left: Self.rowInset, bottom: padding, right: Self.rowInset)
        column.addArrangedSubview(row)
        if loading {
            row.heightAnchor.constraint(equalToConstant: Self.progressHeight).isActive = true
        } else {
            row.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
    }

    /// Applies the same soft shadow each time the card's colours resolve.
    override public func updateLayer() {
        super.updateLayer()
        guard let shadow = shadowStyle(effectiveAppearance) else {
            layer?.shadowOpacity = 0
            return
        }
        layer?.shadowOpacity = 1
        layer?.shadowColor = shadow.colour.cgColor
        layer?.shadowRadius = shadow.blur / 2
        layer?.shadowOffset = CGSize(width: 0, height: -shadow.offset / 2)
    }
}
