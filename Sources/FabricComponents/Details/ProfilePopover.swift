public import AppKit

/// The profile popover measured in DESIGN §3.13.3 and reference captures people/022 and people/024.
nonisolated package enum ProfilePopoverMetrics {
    /// The card's width.
    package static let width: CGFloat = 340
    /// The frame around the portrait and under the actions.
    package static let padding: CGFloat = 16
    /// The portrait's side, with the standard C28 radius.
    package static let photoSide: CGFloat = 72
    /// Space between the portrait and the text beside it.
    package static let photoToIdentity: CGFloat = 12
    /// The minimum measure retained for a name.
    package static let nameMeasure: CGFloat = 40
    /// Space between name and user ID.
    package static let nameGap: CGFloat = 2
    /// The distance from the portrait to the separator.
    package static let separatorGap: CGFloat = 21
    /// The separator below the portrait.
    package static let separatorHeight: CGFloat = 1
    /// The first detail's baseline under the separator.
    package static let firstBaseline: CGFloat = 33
    /// Distance between the detail baselines.
    package static let baselinePitch: CGFloat = 26
    /// The action row's top after the last detail baseline.
    package static let actionTop: CGFloat = 17.5
    /// Side insets of the actions.
    package static let actionInset: CGFloat = 18
    /// Gap between the two available actions.
    package static let actionGap = PillActionMetrics.gap
    /// Height of the actions.
    package static let actionHeight = PillActionMetrics.compactHeight
    /// The origin offset between the detail label and its visible ink.
    package static let textInkInset: CGFloat = 2
    /// Where the detail's ink starts.
    package static let detailInk: CGFloat = 45
    /// The decorative glyph's leading edge.
    package static let glyphX: CGFloat = 17
    /// The decorative glyph's size.
    package static let glyphSide = DetailsGlyphMetrics.cardClock
    /// Raises the glyph centre from the text baseline.
    package static let glyphLift: CGFloat = 5.5
}

/// A profile preview with a portrait, selectable identity, optional details and gated actions.
open class ProfilePopover: NSView {
    /// The fitted status or local time, next to its decorative symbol.
    package struct Detail {
        /// The selectable detail text.
        package let label: NSTextField
        /// The symbol or emoji placed beside it.
        package let glyph: NSView
        /// An emoji's native label may extend beyond the cross-axis glyph slot.
        package let fitGlyph: Bool

        /// A detail line whose native controls the popover arranges.
        package init(label: NSTextField, glyph: NSView, fitGlyph: Bool = false) {
            self.label = label
            self.glyph = glyph
            self.fitGlyph = fitGlyph
        }
    }

    /// A shorthand for this placement's measured dimensions.
    private typealias Metrics = ProfilePopoverMetrics
    /// The portrait tile, whose image is updated through the caller's picture binding.
    private let portrait: NSView
    /// The selectable name.
    private let nameLabel: NSTextField
    /// The selectable user ID.
    private let userLabel: NSTextField
    /// The optional detail rows in reading order.
    private let details: [Detail]
    /// The actions, already checked against account capability.
    private let actions: [NSButton]
    /// The line separating the details and actions from the identity.
    private let separator = CALayer()

    /// Installs the picture, text and available native controls as one accessibility group.
    package init(portrait: NSView, name: NSTextField, user: NSTextField, details: [Detail], actions: [NSButton]) {
        self.portrait = portrait
        self.nameLabel = name
        self.userLabel = user
        self.details = details
        self.actions = actions
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(separator)
        [portrait, name, user].forEach(addSubview)
        for detail in details {
            detail.glyph.setAccessibilityElement(false)
            (detail.glyph as? NSControl)?.cell?.setAccessibilityElement(false)
            addSubview(detail.glyph)
            addSubview(detail.label)
        }
        actions.forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    /// Preview cards are supplied with their content in code.
    public required init?(coder: NSCoder) { nil }

    /// The card reads downward.
    override public var isFlipped: Bool { true }

    /// The line spans the card at this distance from the top.
    private var separatorY: CGFloat { Metrics.padding + Metrics.photoSide + Metrics.separatorGap }

    /// The action row starts under the identity or follows the last detail baseline.
    private var actionsY: CGFloat {
        details.isEmpty ? separatorY + Metrics.padding : baseline(at: details.count - 1) + Metrics.actionTop
    }

    /// The popover fits its available details and actions.
    package var height: CGFloat { (actionsY + Metrics.actionHeight + Metrics.padding).rounded(.up) }

    /// The measured baseline of this optional detail.
    private func baseline(at index: Int) -> CGFloat {
        separatorY + Metrics.firstBaseline + CGFloat(index) * Metrics.baselinePitch
    }

    /// Fits the visible controls with their native typography.
    package func layoutPopover(background: NSColor, divider: NSColor) {
        let width = bounds.width
        portrait.frame = CGRect(x: Metrics.padding, y: Metrics.padding, width: Metrics.photoSide, height: Metrics.photoSide)
        let x = portrait.frame.maxX + Metrics.photoToIdentity
        let available = max(width - Metrics.padding - x, Metrics.nameMeasure)
        nameLabel.sizeToFit()
        userLabel.sizeToFit()
        let block = nameLabel.frame.height + Metrics.nameGap + userLabel.frame.height
        let top = (portrait.frame.midY - block / 2).rounded()
        nameLabel.frame = CGRect(x: x, y: top, width: min(nameLabel.frame.width, available), height: nameLabel.frame.height)
        userLabel.frame = CGRect(x: x, y: nameLabel.frame.maxY + Metrics.nameGap,
                                 width: min(userLabel.frame.width, available), height: userLabel.frame.height)
        placeDetails(width: width)
        placeActions(width: width)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = background.cgColor
        separator.frame = CGRect(x: 0, y: separatorY, width: width, height: Metrics.separatorHeight)
        separator.backgroundColor = divider.cgColor
        CATransaction.commit()
    }

    /// Each available detail contributes one baseline and one glyph slot.
    private func placeDetails(width: CGFloat) {
        for (index, detail) in details.enumerated() {
            let baseline = baseline(at: index)
            let label = detail.label
            label.sizeToFit()
            let leading = Metrics.detailInk - Metrics.textInkInset
            label.frame = CGRect(x: leading, y: (baseline - (label.font?.ascender ?? 0)).rounded(),
                                 width: min(label.frame.width, max(width - Metrics.padding - leading, 0)), height: label.frame.height)
            let side = Metrics.glyphSide
            let slot = CGRect(x: Metrics.glyphX, y: (baseline - Metrics.glyphLift - side / 2).rounded(), width: side, height: side)
            if detail.fitGlyph {
                let size = detail.glyph.fittingSize
                detail.glyph.frame = CGRect(x: slot.midX - size.width / 2, y: slot.midY - size.height / 2, width: size.width, height: size.height)
            } else {
                detail.glyph.frame = slot
            }
        }
    }

    /// The default and secondary action share the row, or a single action takes the row.
    private func placeActions(width: CGFloat) {
        guard !actions.isEmpty else {
            return
        }
        let available = max(width - 2 * Metrics.actionInset - CGFloat(actions.count - 1) * Metrics.actionGap, 0)
        let side = actions.count == 1 ? available : (available / CGFloat(actions.count)).rounded(.down)
        for (index, action) in actions.enumerated() {
            action.frame = CGRect(x: Metrics.actionInset + CGFloat(index) * (side + Metrics.actionGap), y: actionsY,
                                  width: side, height: Metrics.actionHeight)
        }
    }
}
